// The parts of screen control that don't touch Windows: the certificate, Moonlight Web's settings, and pairing it
// with Sunshine so nobody has to type a PIN.
using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace SystemHelper
{
    static class ScreenPairing
    {
        /// Browsers only allow controllers on https, so the screen page gets this PC's own certificate.
        public static void WriteCertificate(string certPath, string keyPath, string machine, string ip)
        {
            using (var rsa = new RSACryptoServiceProvider(2048) { PersistKeyInCsp = false })
            {
                var request = new CertificateRequest("CN=System Helper", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                var names = new SubjectAlternativeNameBuilder();
                names.AddDnsName("localhost");
                names.AddDnsName(machine);
                if (IPAddress.TryParse(ip, out var address)) names.AddIpAddress(address);
                request.CertificateExtensions.Add(names.Build());
                request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(new OidCollection { new Oid("1.3.6.1.5.5.7.3.1") }, false));
                using (var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(800)))
                    File.WriteAllText(certPath, Pem("CERTIFICATE", cert.RawData));
                var k = rsa.ExportParameters(true);
                var body = new MemoryStream();
                foreach (var number in new[] { new byte[] { 0 }, k.Modulus, k.Exponent, k.D, k.P, k.Q, k.DP, k.DQ, k.InverseQ })
                    Der(body, 0x02, number[0] >= 0x80 ? Prefix(number) : number);
                var key = new MemoryStream();
                Der(key, 0x30, body.ToArray());
                File.WriteAllText(keyPath, Pem("RSA PRIVATE KEY", key.ToArray()));
            }
        }

        static byte[] Prefix(byte[] number)
        {
            var positive = new byte[number.Length + 1]; // a leading zero keeps it from reading as negative
            number.CopyTo(positive, 1);
            return positive;
        }

        static void Der(Stream to, byte tag, byte[] value)
        {
            to.WriteByte(tag);
            int n = value.Length;
            if (n < 128) to.WriteByte((byte)n);
            else if (n < 256) { to.WriteByte(0x81); to.WriteByte((byte)n); }
            else { to.WriteByte(0x82); to.WriteByte((byte)(n >> 8)); to.WriteByte((byte)n); }
            to.Write(value, 0, n);
        }

        static string Pem(string label, byte[] data) =>
            $"-----BEGIN {label}-----\n{Convert.ToBase64String(data, Base64FormattingOptions.InsertLineBreaks).Replace("\r", "")}\n-----END {label}-----\n";

        /// setup: only this PC can reach it, and the first sign-in becomes the owner. Otherwise: open to the home network.
        /// No outside (STUN) servers, so nothing leaves the network.
        public static string Settings(bool setup, int port) => @"{
  ""data_storage"": { ""type"": ""json"", ""path"": ""server/data.json"", ""session_expiration_check_interval"": { ""secs"": 300, ""nanos"": 0 } },
  ""webrtc"": { ""ice_servers"": [] },
  ""web_server"": {
    ""bind_address"": """ + (setup ? "127.0.0.1" : "0.0.0.0") + ":" + port + @""",
    ""certificate"": { ""private_key_pem"": ""server/key.pem"", ""certificate_pem"": ""server/cert.pem"" },
    ""session_cookie_secure"": true,
    ""session_cookie_expiration"": { ""secs"": 2592000, ""nanos"": 0 },
    ""first_login_create_admin"": " + (setup ? "true" : "false") + @",
    ""first_login_assign_global_hosts"": true
  },
  ""log"": { ""level_filter"": ""WARN"", ""file_path"": ""server/log.txt"" }
}";

        /// Creates the owner in Moonlight Web, adds this PC's Sunshine and pairs the two.
        public static async Task Pair(string web, string sunshine, string password, string sunshineUser, string sunshinePassword, CancellationToken ct)
        {
            var handler = new HttpClientHandler
            {
                // Both ends made their own certificates; accepted only from this PC itself.
                ServerCertificateCustomValidationCallback = (request, c, chain, errors) => request.RequestUri.IsLoopback,
            };
            using (var http = new HttpClient(handler))
            {
                var basic = new AuthenticationHeaderValue("Basic", Convert.ToBase64String(Encoding.ASCII.GetBytes(sunshineUser + ":" + sunshinePassword)));

                async Task<string> Call(string url, string json, bool toSunshine = false)
                {
                    var request = new HttpRequestMessage(json == null ? HttpMethod.Get : HttpMethod.Post, url);
                    if (json != null) request.Content = new StringContent(json, Encoding.UTF8, "application/json");
                    if (toSunshine) request.Headers.Authorization = basic;
                    using (var response = await http.SendAsync(request, ct))
                    {
                        response.EnsureSuccessStatusCode();
                        return await response.Content.ReadAsStringAsync();
                    }
                }

                // Both programs need a few seconds after starting.
                async Task<string> Wait(Func<Task<string>> attempt, string what)
                {
                    Exception last = null;
                    for (int i = 0; i < 60; i++)
                    {
                        try { var found = await attempt(); if (found != null) return found; }
                        catch (Exception ex) when (!ct.IsCancellationRequested) { last = ex; }
                        await Task.Delay(1000, ct);
                    }
                    throw new Exception(what + (last == null ? "" : " (" + last.Message + ")"), last);
                }

                string Find(string text, string pattern)
                {
                    var m = Regex.Match(text, pattern);
                    return m.Success ? m.Groups[1].Value : null;
                }

                await Wait(() => Call(web + "/api/login", "{\"name\":\"owner\",\"password\":\"" + password + "\"}"), "the screen page didn't start");
                string host = await Wait(async () => Find(await Call(web + "/api/host", "{\"address\":\"localhost\",\"http_port\":null}"), "\"host_id\":(\\d+)"), "Sunshine didn't start");

                var pairing = new HttpRequestMessage(HttpMethod.Post, web + "/api/pair") { Content = new StringContent("{\"host_id\":" + host + "}", Encoding.UTF8, "application/json") };
                using (var response = await http.SendAsync(pairing, HttpCompletionOption.ResponseHeadersRead, ct))
                using (ct.Register(response.Dispose))
                {
                    response.EnsureSuccessStatusCode();
                    var lines = new StreamReader(await response.Content.ReadAsStreamAsync());
                    string pin = Find(await lines.ReadLineAsync() ?? "", "\"Pin\":\"(\\d{4})\"") ?? throw new Exception("pairing didn't give a PIN");
                    string id = await Wait(async () => Find(await Call(sunshine + "/api/pin", null, true), "\"id\":\"([0-9a-fA-F]{32})\""), "Sunshine never saw the pairing request");
                    await Call(sunshine + "/api/pin", "{\"pairing_id\":\"" + id + "\",\"pin\":\"" + pin + "\",\"name\":\"System Helper\"}", true);
                    if (!(await lines.ReadLineAsync() ?? "").Contains("\"Paired\"")) throw new Exception("Sunshine refused the pairing");
                }
            }
        }
    }
}
