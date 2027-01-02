using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Message = System.Collections.Generic.Dictionary<string, object>;

namespace Crn.Driver
{
    internal sealed class Binding
    {
        internal string User, Session, Serial, Spawn;
    }

    internal sealed class Session
    {
        private sealed class Train
        {
            internal string Id, Owner, Series;
            internal ulong Epoch, Sequence;
            internal double[][] Poses;
            internal double Speed;
            internal DateTime Received;

            internal void Update(Message message)
            {
                var epoch = Convert.ToUInt64(message["poseEpoch"]);
                var sequence = Convert.ToUInt64(message["poseSeq"]);
                if (epoch < Epoch || (epoch == Epoch && sequence <= Sequence)) return;
                Epoch = epoch;
                Sequence = sequence;
                Poses = ((object[])message["poses"]).Cast<object[]>().Select(row => row.Select(value => Convert.ToDouble(value)).ToArray()).ToArray();
                if (Poses.Length != Catalog.Formations[Series].Count || Poses.Any(pose => pose.Length != 6))
                    throw new InvalidDataException("Train pose count mismatch");
                Speed = Convert.ToDouble(message["speedMps"]);
                Received = DateTime.UtcNow;
            }
        }

        private readonly Scene scene;
        private readonly Binding binding;
        private readonly Dictionary<string,Train> trains = new Dictionary<string,Train>();
        private readonly Dictionary<string,string> players = new Dictionary<string,string>();
        private readonly Dictionary<string,string> devices = new Dictionary<string,string>();
        private string user, owned, pending;
        private ulong applied;
        private long frameSeq;
        private bool ready, resync, matched;
        private DateTime lastResponse, commandSent;
        private GameFrame current;

        internal Session(Scene selected) { scene = selected; binding = scene.Binding; }
        internal string User { get { return user; } }
        internal string Owned { get { return owned; } }
        internal int Devices { get { return devices.Count; } }
        internal int Users { get { return players.Count; } }
        internal int Trains { get { return trains.Count; } }
        internal bool Ready { get { return ready; } }

        private void Device(Message item)
        {
            devices[item["kind"] + ":" + item["deviceId"]] = item["value"] as string;
        }

        private void AddTrain(Message item)
        {
            var train = new Train { Id = (string)item["trainId"], Owner = (string)item["ownerUserId"],
                Series = Catalog.Identify((object[])item["formation"]) };
            train.Update(item);
            trains[train.Id] = train;
            if (train.Owner == user) {
                owned = train.Id;
                matched = user == binding.User && (item.ContainsKey("spawnId") ? (string)item["spawnId"] == binding.Spawn : pending != null);
            }
        }

        internal void Accept(Message message)
        {
            var type = (string)message["type"];
            switch (type) {
                case "room.joined":
                    if ((string)message["role"] != "driver") throw new InvalidOperationException("DRIVER_ONLY");
                    if ((string)message["routeId"] != scene.RouteId) throw new InvalidOperationException("CLIENT_OR_SCENE_MISMATCH");
                    user = (string)message["userId"];
                    break;
                case "room.snapshot":
                    if (user == null || (string)message["routeId"] != scene.RouteId ||
                        Convert.ToInt32(message["routeRevision"]) != 1 || Convert.ToInt32(message["vehicleCatalogRevision"]) != Catalog.Revision)
                        throw new InvalidOperationException("CLIENT_OR_SCENE_MISMATCH");
                    owned = pending = null;
                    matched = false;
                    applied = Convert.ToUInt64(message["baseSeq"]);
                    players.Clear(); trains.Clear(); devices.Clear();
                    foreach (string id in (object[])message["users"]) players[id] = "";
                    foreach (Message device in (object[])message["devices"]) Device(device);
                    if (devices.Count != scene.Devices) throw new InvalidOperationException("CLIENT_OR_SCENE_MISMATCH");
                    foreach (Message train in (object[])message["trains"]) AddTrain(train);
                    ready = true;
                    break;
                case "room.event":
                    var seq = Convert.ToUInt64(message["roomSeq"]);
                    if (!ready || seq <= applied) break;
                    if (seq != applied + 1) { ready = false; resync = true; break; }
                    var payload = (Message)message["payload"];
                    switch ((string)message["eventType"]) {
                        case "device.changed": Device(payload); break;
                        case "train.claimed": AddTrain(payload); break;
                        case "train.released":
                            var id = (string)payload["trainId"];
                            trains.Remove(id);
                            if (owned == id) { owned = null; matched = false; }
                            break;
                        default: throw new InvalidDataException("Unexpected event");
                    }
                    applied = seq;
                    break;
                case "command.result":
                    if (!(bool)message["ok"]) throw new InvalidOperationException((string)message["code"]);
                    if ((string)message["requestId"] == pending) {
                        pending = null;
                        if (Convert.ToUInt64(message["roomSeq"]) > applied) { ready = false; resync = true; }
                    }
                    break;
                case "player.joined": players[(string)message["userId"]] = ""; break;
                case "player.left": players.Remove((string)message["userId"]); break;
                case "player.frame":
                    players[(string)message["userId"]] = String.Format(CultureInfo.InvariantCulture, "{0}   X {1:F0}   Y {2:F0} m",
                        (string)message["activity"] == "walking" ? "步行" : "驾驶", Convert.ToDouble(message["xCm"]) / 100, Convert.ToDouble(message["yCm"]) / 100);
                    break;
                case "train.frame":
                    Train target;
                    if (ready && trains.TryGetValue((string)message["trainId"], out target) && target.Owner == (string)message["ownerUserId"])
                        target.Update(message);
                    break;
            }
        }

        private Message Command(string type)
        {
            pending = Guid.NewGuid().ToString();
            commandSent = DateTime.UtcNow;
            return new Message { {"type",type}, {"requestId",pending} };
        }

        internal IEnumerable<Message> Publish(GameFrame frame)
        {
            current = frame;
            lastResponse = DateTime.UtcNow;
            if (!ready) yield break;
            bool outside = frame.State == "outside" || frame.RouteId != scene.RouteId;
            bool bound = frame.State == "bound";
            bool same = matched && binding.Session == frame.Session && binding.Serial == frame.Serial;
            if (pending == null && owned != null && matched &&
                (outside || binding.Session != frame.Session || frame.State == "removed" || (bound && !same))) {
                var release = Command("train.release");
                release["trainId"] = owned;
                release["reason"] = outside || binding.Session != frame.Session ? "world_change" : "despawn";
                yield return release;
                yield break;
            }
            if (outside) yield break;
            var sequence = (++frameSeq).ToString(CultureInfo.InvariantCulture);
            var driving = bound && same && owned != null && frame.AtCab;
            var player = new Message { {"type","player.frame"}, {"frameSeq",sequence}, {"activity",driving ? "driving" : "walking"},
                {"xCm",frame.X}, {"yCm",frame.Y}, {"zCm",frame.Z}, {"yawDeg",frame.Yaw}, {"speedMps",frame.Speed} };
            if (driving) player["cabTrainId"] = owned;
            yield return player;
            if (!bound || pending != null) yield break;
            Message train;
            if (owned == null) {
                if (!frame.AtCab) yield break;
                binding.User = user; binding.Serial = frame.Serial; binding.Session = frame.Session;
                binding.Spawn = Guid.NewGuid().ToString();
                train = Command("train.claim");
                train["spawnId"] = binding.Spawn;
                train["seatCarIndex"] = frame.Seat;
                train["formation"] = Catalog.Formations[frame.Series];
            } else if (same) {
                train = new Message { {"type","train.frame"}, {"trainId",owned} };
            } else yield break;
            train["poseSeq"] = sequence;
            train["poses"] = frame.Poses;
            train["speedMps"] = frame.TrainSpeed;
            yield return train;
        }

        private static double Distance(GameFrame local, Train train)
        {
            return train.Poses.Min(pose => Math.Pow(local.X-pose[0],2) + Math.Pow(local.Y-pose[1],2) + Math.Pow(local.Z-pose[2],2));
        }

        internal GameFrame Exchange(Bridge bridge, bool render)
        {
            var nearest = ready && render && current != null && current.RouteId == scene.RouteId && current.State != "outside"
                ? trains.Values.Where(train => train.Owner != user && Catalog.Renderable(train.Series) &&
                    (DateTime.UtcNow - train.Received).TotalSeconds < 4).OrderBy(train => Distance(current,train)).FirstOrDefault()
                : null;
            return nearest == null ? bridge.Exchange("0", "0", null) : bridge.Exchange(nearest.Id, nearest.Series, nearest.Poses);
        }

        internal string Status()
        {
            if (!ready) return "同步场景中";
            if (owned != null && !matched) return "原车绑定不匹配，请断开 30 秒后重新连接";
            if (current == null || (DateTime.UtcNow - lastResponse).TotalSeconds > 3) return "等待 TSW 游戏数据";
            if (current.State == "outside") return "当前游戏场景不匹配";
            if (pending != null) return "等待服务器确认";
            if (current.State == "pending") return "车体视图暂缺，保留认领";
            return (current.AtCab ? "驾驶席" : "步行") + (owned == null ? "" : "   ·   BR" + trains[owned].Series + " 已认领 #" + owned);
        }

        internal string Roster()
        {
            var lines = players.Where(peer => peer.Key != user).Select(peer => "#" + peer.Key + "    " + peer.Value).ToList();
            foreach (var train in trains.Values.Where(item => item.Owner != user)) {
                lines.Add(String.Format("#{0}    {1}    {2} 节    {3:F1} km/h", train.Owner,
                    "BR" + train.Series, train.Poses.Length, Math.Abs(train.Speed)*3.6));
            }
            return lines.Count == 0 ? "暂无其他驾驶员" : String.Join(Environment.NewLine,lines);
        }

        internal async Task Run(Transport socket, Bridge bridge, Func<bool> render, Action<Session> report, CancellationToken token)
        {
            var watch = Stopwatch.StartNew();
            var read = socket.Read();
            long next = 0, lastReport = -500;
            while (!token.IsCancellationRequested) {
                if (read.IsCompleted) {
                    Accept(await read.ConfigureAwait(false));
                    read = socket.Read();
                }
                if (resync || (pending != null && (DateTime.UtcNow - commandSent).TotalSeconds > 5)) {
                    ready = false; resync = false; pending = null;
                    await socket.Send(new Message { {"type","room.resync"} }).ConfigureAwait(false);
                }
                if (watch.ElapsedMilliseconds >= next) {
                    next = watch.ElapsedMilliseconds + 100;
                    if (ready) {
                        var frame = Exchange(bridge, render());
                        if (frame != null) foreach (var message in Publish(frame)) await socket.Send(message).ConfigureAwait(false);
                    }
                    if (watch.ElapsedMilliseconds - lastReport >= 350) {
                        lastReport = watch.ElapsedMilliseconds;
                        report(this);
                    }
                }
                if (!read.IsCompleted) await Task.WhenAny(read, Task.Delay((int)Math.Max(1,next-watch.ElapsedMilliseconds),token)).ConfigureAwait(false);
            }
        }
    }
}