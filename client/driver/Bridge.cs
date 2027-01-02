using System;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace Crn.Driver
{
    internal sealed class GameFrame
    {
        internal string Session, State, Serial, RouteId, Series;
        internal bool AtCab;
        internal int Seat;
        internal double X, Y, Z, Yaw, Speed, TrainSpeed;
        internal double[][] Poses;

        private static double Number(string text)
        {
            double number;
            if (!Double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out number) ||
                Double.IsNaN(number) || Math.Abs(number) > 1e9) throw new FormatException("Invalid coordinate");
            return number;
        }

        internal static GameFrame Parse(string text, string nonce, long sent, ref long received, Scene scene)
        {
            if (text.Length > 8192 || !text.EndsWith("\n", StringComparison.Ordinal)) return null;
            var rows = text.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            if (rows.Length < 2) return null;
            var tail = rows.Last().Split('\t');
            long tick;
            if (tail.Length != 4 || tail[0] != "END" || tail[1] != nonce || !Int64.TryParse(tail[2], out tick) ||
                tick <= received || tick > sent || sent - tick > 20 || !Regex.IsMatch(tail[3], @"^[0-9]+-[0-9]+$")) return null;
            var fields = rows[0].Split('\t');
            if (fields.Length < 3 || fields[0] != "CRN2" || !tail[3].EndsWith("-" + fields[1], StringComparison.Ordinal)) return null;
            var frame = new GameFrame { Session = tail[3], State = "outside", Poses = new double[0][] };
            if (fields.Length == 3 && fields[2] == "outside" && rows.Length == 2) { received = tick; return frame; }
            if (fields.Length != 16 || fields[3] != scene.RouteId || !Regex.IsMatch(fields[10], "^[0-9]+$")) return null;
            frame.RouteId = fields[3];
            frame.Series = fields[15];
            frame.State = fields[9];
            frame.Serial = fields[10];
            frame.AtCab = fields[11] == "1";
            int count;
            if (!Int32.TryParse(fields[12], out frame.Seat) || !Int32.TryParse(fields[13], out count) ||
                rows.Length != count + 2 || (fields[11] != "0" && fields[11] != "1")) return null;
            if (frame.State == "bound") {
                if (!Catalog.Formations.ContainsKey(frame.Series) || Catalog.Formations[frame.Series].Count != count ||
                    (frame.Seat != 1 && frame.Seat != count) || frame.Serial == "0") return null;
            } else if (count != 0 || frame.AtCab || (frame.State != "removed" && frame.State != "pending" && frame.State != "none")) return null;
            frame.X = Number(fields[4]); frame.Y = Number(fields[5]); frame.Z = Number(fields[6]);
            frame.Yaw = Number(fields[7]); frame.Speed = Number(fields[8]); frame.TrainSpeed = Number(fields[14]);
            frame.Poses = rows.Skip(1).Take(count).Select(row => row.Split('\t').Select(Number).ToArray()).ToArray();
            if (frame.Poses.Any(row => row.Length != 6 || row.Skip(3).Any(value => Math.Abs(value) > 360))) return null;
            received = tick;
            return frame;
        }
    }

    internal sealed class Bridge
    {
        private readonly string folder;
        private readonly Scene scene;
        private readonly string nonce = Guid.NewGuid().ToString("N");
        private long sent, received;
        private string session = "0";
        private DateTime lastFrame;

        internal Bridge(string path, Scene selected) { folder = path; scene = selected; }

        internal GameFrame Exchange(string remoteId, string series, double[][] poses)
        {
            var input = Path.Combine(folder, "crn-link-in.tsv");
            var temp = input + "." + nonce + ".tmp";
            var output = Path.Combine(folder, "crn-link-out.tsv");
            var now = DateTime.UtcNow;
            if (session == "0" || (now - lastFrame).TotalSeconds > 2 || poses == null ||
                !Catalog.Formations.ContainsKey(series) || poses.Length != Catalog.Formations[series].Count) remoteId = "0";
            var packet = new StringBuilder();
            packet.AppendFormat(CultureInfo.InvariantCulture, "CRN2\t{0}\t{1}\t{2}\t{3}\t{4}\t{5}\t{6}\n", nonce,
                DateTimeOffset.UtcNow.ToUnixTimeSeconds(), ++sent, session, remoteId, scene.RouteId, remoteId == "0" ? "0" : series);
            if (remoteId != "0") {
                foreach (var pose in poses) packet.Append(String.Join("\t", pose.Select(number => number.ToString("R", CultureInfo.InvariantCulture)))).Append('\n');
            }
            packet.Append("END\n");
            try {
                File.WriteAllText(temp, packet.ToString(), new UTF8Encoding(false));
                if (File.Exists(input)) File.Replace(temp, input, null); else File.Move(temp, input);
                if (!File.Exists(output)) return null;
                using (var file = new FileStream(output, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                using (var reader = new StreamReader(file, Encoding.UTF8)) {
                    if (file.Length > 8192) return null;
                    var frame = GameFrame.Parse(reader.ReadToEnd(), nonce, sent, ref received, scene);
                    if (frame != null) {
                        session = frame.State == "outside" ? "0" : frame.Session;
                        lastFrame = now;
                    }
                    return frame;
                }
            } catch (IOException) { return null; }
              catch (FormatException) { return null; }
        }
    }
}