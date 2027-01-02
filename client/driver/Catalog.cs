using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using Message = System.Collections.Generic.Dictionary<string, object>;

namespace Crn.Driver
{
    internal sealed class Scene
    {
        internal string RouteId, Name;
        internal int Devices;
        internal readonly Binding Binding = new Binding();
        public override string ToString() { return Name; }
    }

    internal static class Catalog
    {
        internal const int Revision = 2;
        internal const string FileName = "playtest-v2.tsv";
        internal static readonly List<Scene> Scenes = new List<Scene>();
        internal static readonly Dictionary<string,List<Message>> Formations = new Dictionary<string,List<Message>>();
        private static readonly HashSet<int> Views = new HashSet<int>();
        private static readonly string[] Lines;

        static Catalog()
        {
            using (var reader = new StreamReader(typeof(Catalog).Assembly.GetManifestResourceStream(FileName), Encoding.UTF8)) {
                Lines = reader.ReadToEnd().Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            }
            foreach (var line in Lines) {
                var fields = line.Split('\t');
                switch (fields[0]) {
                    case "route":
                        Scenes.Add(new Scene { RouteId = fields[1], Name = fields[2],
                            Devices = Int32.Parse(fields[3]) + Int32.Parse(fields[4]) });
                        break;
                    case "car":
                        if (!Formations.ContainsKey(fields[1])) Formations.Add(fields[1], new List<Message>());
                        Formations[fields[1]].Add(new Message { { "vehicleId", Int32.Parse(fields[2]) }, { "reverse", fields[3] == "1" } });
                        break;
                    case "view": Views.Add(Int32.Parse(fields[1])); break;
                    default: throw new InvalidDataException("Invalid playtest catalog");
                }
            }
        }

        internal static bool MatchesPlugin(string folder)
        {
            var file = Path.Combine(folder, "Scripts", FileName);
            return File.Exists(file) && Lines.SequenceEqual(File.ReadLines(file, Encoding.UTF8));
        }

        internal static bool Renderable(string series)
        {
            return series == "406" || Formations[series].All(car => Views.Contains((int)car["vehicleId"]));
        }

        internal static string Identify(object[] formation)
        {
            foreach (var candidate in Formations) {
                if (candidate.Value.Count != formation.Length) continue;
                if (candidate.Value.Zip(formation.Cast<Message>(), (expected, actual) =>
                    (int)expected["vehicleId"] == Convert.ToInt32(actual["vehicleId"]) &&
                    (bool)expected["reverse"] == (bool)actual["reverse"]).All(match => match)) return candidate.Key;
            }
            throw new InvalidDataException("Unknown train formation");
        }
    }
}