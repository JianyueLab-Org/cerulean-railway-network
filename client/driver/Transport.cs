using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.WebSockets;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace Crn.Driver
{
    internal sealed class Transport : IDisposable
    {
        private readonly ClientWebSocket socket = new ClientWebSocket();
        private readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 1048576, RecursionLimit = 24 };
        private readonly byte[] buffer = new byte[16384];
        private readonly CancellationToken token;
        private string room;

        internal static void ConfigureTls(string publicCertificate)
        {
            var certificate = new X509Certificate2(publicCertificate);
            var expected = certificate.RawData;
            var from = certificate.NotBefore.ToUniversalTime();
            var until = certificate.NotAfter.ToUniversalTime();
            certificate.Dispose();
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            ServicePointManager.ServerCertificateValidationCallback = (sender, actual, chain, errors) =>
                actual != null && DateTime.UtcNow >= from && DateTime.UtcNow <= until &&
                expected.SequenceEqual(actual.GetRawCertData());
        }

        internal Transport(CancellationToken cancellation)
        {
            token = cancellation;
            socket.Options.Proxy = null;
            socket.Options.KeepAliveInterval = TimeSpan.FromSeconds(5);
        }

        internal async Task Connect(Uri endpoint, string email, string password, string invitation, Scene scene)
        {
            if (endpoint.Scheme != "wss" || endpoint.AbsolutePath != "/crn" || endpoint.UserInfo != "" ||
                endpoint.Query != "" || endpoint.Fragment != "") throw new ArgumentException("WSS endpoint required");
            using (var timeout = CancellationTokenSource.CreateLinkedTokenSource(token)) {
                timeout.CancelAfter(TimeSpan.FromSeconds(10));
                await socket.ConnectAsync(endpoint, timeout.Token).ConfigureAwait(false);
            }
            var auth = new Dictionary<string,object> {
                { "type", String.IsNullOrEmpty(invitation) ? "auth.login" : "auth.register" },
                { "email", email }, { "password", password }, { "routeId", scene.RouteId },
                { "routeRevision", 1 }, { "vehicleCatalogRevision", Catalog.Revision }
            };
            if (!String.IsNullOrEmpty(invitation)) auth.Add("invite", invitation);
            await Send(auth).ConfigureAwait(false);
        }

        internal async Task Send(Dictionary<string,object> message)
        {
            message["v"] = 1;
            if (room != null) message["roomId"] = room;
            var bytes = Encoding.UTF8.GetBytes(json.Serialize(message));
            await socket.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, token).ConfigureAwait(false);
        }

        internal async Task<Dictionary<string,object>> Read()
        {
            using (var stream = new MemoryStream()) {
                while (true) {
                    var part = await socket.ReceiveAsync(new ArraySegment<byte>(buffer), token).ConfigureAwait(false);
                    if (part.MessageType == WebSocketMessageType.Close) {
                        if ((int?)part.CloseStatus == 4001) throw new InvalidOperationException("SESSION_REPLACED");
                        throw new IOException("Connection closed");
                    }
                    if (part.MessageType != WebSocketMessageType.Text || stream.Length + part.Count > json.MaxJsonLength)
                        throw new InvalidDataException("Invalid WSS frame");
                    stream.Write(buffer, 0, part.Count);
                    if (!part.EndOfMessage) continue;
                    var message = json.DeserializeObject(Encoding.UTF8.GetString(stream.ToArray())) as Dictionary<string,object>;
                    if (message == null || Convert.ToInt32(message["v"]) != 1) throw new InvalidDataException("Protocol mismatch");
                    var received = (string)message["roomId"];
                    if (room == null && (string)message["type"] == "room.joined") room = received;
                    if (room != null && room != received) throw new InvalidDataException("Scene mismatch");
                    return message;
                }
            }
        }

        public void Dispose() { socket.Dispose(); }
    }
}