using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace Crn.Driver
{
    internal static class Smoke
    {
        internal static void Main(string[] args)
        {
            Transport.ConfigureTls(Path.Combine(args[0], "server.cer"));
            long sequence = 0;
            var data = Console.In.ReadToEnd();
            var series = args.Length > 2 ? args[2] : "422";
            var routeId = series == "422" ? "/KolnAachen/Map/KolnAachenMap" : "/NurnbergWurzburg/Map/NuernbergWuerzburgMap";
            var scene = Catalog.Scenes.Single(item => item.RouteId == routeId);
            var other = Catalog.Scenes.Single(item => item != scene);
            if (GameFrame.Parse(data, new String('a',32), 2, ref sequence, other) != null) throw new Exception("Wrong scene accepted");
            var frame = GameFrame.Parse(data, new String('a',32), 2, ref sequence, scene);
            if (frame == null || frame.Series != series || frame.Poses.Length != (series == "401" ? 11 : 4) || frame.X != -4990)
                throw new Exception("Lua frame failed");
            Run(new Uri(args[1]), File.ReadAllText(Path.Combine(args[0], "invite")).Trim(), frame, scene).GetAwaiter().GetResult();
        }

        private static async Task Run(Uri endpoint, string invite, GameFrame frame, Scene scene)
        {
            using (var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15)))
            using (var socket = new Transport(timeout.Token)) {
                await socket.Connect(endpoint, "crn-" + Guid.NewGuid() + "@example.invalid", Guid.NewGuid().ToString(), invite, scene);
                var session = new Session(scene);
                session.Accept(await socket.Read());
                session.Accept(await socket.Read());
                if (!session.Ready || session.Devices != scene.Devices) throw new Exception("Snapshot mismatch");
                foreach (var message in session.Publish(frame)) await socket.Send(message);
                await Confirm(socket,session);
                if (session.Owned == null || !session.Status().Contains("BR" + frame.Series)) throw new Exception("Claim failed");
                frame.AtCab = false;
                var walking = session.Publish(frame).ToList();
                if ((string)walking[0]["activity"] != "walking" || (string)walking[1]["type"] != "train.frame")
                    throw new Exception("Lost train while walking");
                foreach (var message in walking) await socket.Send(message);
                frame.State = "removed";
                foreach (var message in session.Publish(frame)) await socket.Send(message);
                await Confirm(socket,session);
                if (session.Owned != null) throw new Exception("Release failed");
                Console.WriteLine("PASS: Lua -> Windows -> WSS, BR{0}, {1} devices, claim, walk, release", frame.Series, scene.Devices);
            }
        }

        private static async Task Confirm(Transport socket, Session session)
        {
            while (true) {
                var message = await socket.Read();
                session.Accept(message);
                if ((string)message["type"] == "command.result") return;
            }
        }
    }
}