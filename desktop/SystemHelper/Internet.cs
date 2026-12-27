// What the Writer page may do on the internet: search, and read a page as text. The limits are enforced here,
// not by asking the model: only GET, only public addresses, no cookies or sign-ins, nothing saved or run.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Xml.Linq;

namespace SystemHelper
{
    static class Web
    {
        const int MaxBytes = 2_000_000, PageChars = 7000, MaxLinks = 30;

        public struct Result { public string Title, Url, Snippet; }
        public struct Page { public string Text; public List<string> Links; }

        /// False for this PC, the home network and every other address that isn't the public internet.
        public static bool IsPublic(IPAddress ip)
        {
            if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
            var b = ip.GetAddressBytes();
            if (ip.AddressFamily == AddressFamily.InterNetwork)
                return !(b[0] == 0 || b[0] == 10 || b[0] == 127 || b[0] >= 224
                    || (b[0] == 100 && b[1] >= 64 && b[1] < 128) || (b[0] == 169 && b[1] == 254)
                    || (b[0] == 172 && b[1] >= 16 && b[1] < 32) || (b[0] == 192 && b[1] == 168)
                    || (b[0] == 192 && b[1] == 0) || (b[0] == 198 && (b[1] == 18 || b[1] == 19)));
            // IPv6: only global addresses, minus the ranges that tunnel to an IPv4 address (2002::/16, Teredo).
            return (b[0] & 0xE0) == 0x20 && !(b[0] == 0x20 && b[1] == 0x02) && !(b[0] == 0x20 && b[1] == 0x01 && b[2] == 0 && b[3] == 0);
        }

        /// Why this address may not be opened, or null if it may.
        public static string Refuse(Uri u)
        {
            if (u.Scheme != "http" && u.Scheme != "https") return "Only http and https pages can be opened.";
            if (!u.IsDefaultPort) return "Unusual ports are blocked.";
            if (u.UserInfo != "") return "Addresses with a sign-in in them are blocked.";
            string host = u.DnsSafeHost.TrimEnd('.').ToLowerInvariant();
            if (IPAddress.TryParse(host, out var ip)) return IsPublic(ip) ? null : "This PC and the home network are blocked.";
            if (!host.Contains(".") || host.EndsWith(".local") || host.EndsWith(".localhost") || host.EndsWith(".lan")
                || host.EndsWith(".internal") || host.EndsWith(".home.arpa")) return "This PC and the home network are blocked.";
            return null;
        }

        internal static HttpWebRequest Request(Uri url)
        {
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.AllowAutoRedirect = false; // every hop is checked
            req.Proxy = null; // so the address below is the site's own
            req.ConnectionGroupName = "web";
            req.UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) SystemHelper";
            req.Accept = "text/html,text/plain,application/json,application/xml";
            req.Headers["Accept-Language"] = "en-US,en;q=0.8";
            req.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
            // Checked on the address actually being connected to, so a site name that points at 192.168.x.x is caught too.
            req.ServicePoint.BindIPEndPointDelegate = (point, remote, tries) =>
                IsPublic(remote.Address) ? null : throw new InvalidOperationException("This PC and the home network are blocked.");
            return req;
        }

        /// The final address and the text behind it, following up to 5 redirects.
        static async Task<(Uri url, string type, string body)> Get(Uri url, CancellationToken ct)
        {
            using (var limit = CancellationTokenSource.CreateLinkedTokenSource(ct))
            {
                limit.CancelAfter(TimeSpan.FromSeconds(20));
                for (int hop = 0; hop < 6; hop++)
                {
                    string no = Refuse(url);
                    if (no != null) throw new InvalidOperationException(no);
                    var req = Request(url);
                    using (limit.Token.Register(req.Abort))
                    {
                        try
                        {
                            using (var r = (HttpWebResponse)await req.GetResponseAsync())
                            {
                                int code = (int)r.StatusCode;
                                if (code >= 300 && code < 400 && r.Headers["Location"] != null) { url = new Uri(url, r.Headers["Location"]); continue; }
                                string type = (r.ContentType ?? "").Split(';')[0].Trim().ToLowerInvariant();
                                if (!type.StartsWith("text/") && !type.Contains("json") && !type.Contains("xml"))
                                    throw new InvalidOperationException("Only web pages and text can be read, not " + (type == "" ? "unknown files" : type) + ".");
                                var data = new MemoryStream();
                                using (var s = r.GetResponseStream())
                                {
                                    var buf = new byte[1 << 16];
                                    int n;
                                    while (data.Length < MaxBytes && (n = await s.ReadAsync(buf, 0, buf.Length, limit.Token)) > 0) data.Write(buf, 0, n);
                                }
                                Encoding enc = Encoding.UTF8;
                                try { if (!string.IsNullOrEmpty(r.CharacterSet) && r.ContentType.Contains("charset")) enc = Encoding.GetEncoding(r.CharacterSet.Trim('"')); } catch { }
                                return (url, type, enc.GetString(data.ToArray()));
                            }
                        }
                        catch (Exception ex) when (limit.IsCancellationRequested)
                        {
                            ct.ThrowIfCancellationRequested();
                            throw new InvalidOperationException("The site took too long.", ex);
                        }
                    }
                }
                throw new InvalidOperationException("Too many redirects.");
            }
        }

        public static async Task<List<Result>> Search(string query, CancellationToken ct)
        {
            string q = Uri.EscapeDataString(query);
            try
            {
                var found = ReadDuck((await Get(new Uri("https://html.duckduckgo.com/html/?q=" + q), ct)).body);
                if (found.Count > 0) return found;
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex) { Helper.Log("DuckDuckGo search failed: " + ex.Message); }
            // DuckDuckGo sometimes asks for a human; Bing's feed still answers then.
            var rss = (await Get(new Uri("https://www.bing.com/search?format=rss&q=" + q), ct)).body;
            return XDocument.Parse(rss).Descendants("item").Take(8)
                .Select(i => new Result { Title = (string)i.Element("title"), Url = (string)i.Element("link"), Snippet = (string)i.Element("description") })
                .Where(r => r.Url != null).ToList();
        }

        internal static List<Result> ReadDuck(string html)
        {
            var list = new List<Result>();
            // Each result is a title link, usually followed by its snippet.
            var links = Regex.Matches(html, @"<a[^>]*class=""result__a""[^>]*href=""([^""]+)""[^>]*>(.*?)</a>", RegexOptions.Singleline);
            for (int i = 0; i < links.Count && list.Count < 8; i++)
            {
                string href = WebUtility.HtmlDecode(links[i].Groups[1].Value);
                var real = Regex.Match(href, @"[?&]uddg=([^&]+)");
                if (real.Success) href = Uri.UnescapeDataString(real.Groups[1].Value);
                if (!href.StartsWith("http") || href.Contains("duckduckgo.com/y.js")) continue; // ads
                int end = i + 1 < links.Count ? links[i + 1].Index : html.Length;
                var snippet = Regex.Match(html.Substring(links[i].Index, end - links[i].Index), @"class=""result__snippet""[^>]*>(.*?)</a>", RegexOptions.Singleline);
                list.Add(new Result { Title = Plain(links[i].Groups[2].Value), Url = href, Snippet = Plain(snippet.Groups[1].Value) });
            }
            return list;
        }

        static string Plain(string html) => Regex.Replace(WebUtility.HtmlDecode(Regex.Replace(html, "<[^>]+>", "")), @"\s+", " ").Trim();

        /// A page as readable text (part 1, 2, …) plus the links on it.
        public static async Task<Page> Open(Uri url, int part, CancellationToken ct)
        {
            var (final, type, body) = await Get(url, ct);
            return Read(final, type.Contains("html") ? body : null, body, part);
        }

        internal static Page Read(Uri url, string html, string plain, int part)
        {
            var links = new List<string>();
            var listed = new StringBuilder();
            string text = plain;
            if (html != null)
            {
                const RegexOptions o = RegexOptions.Singleline | RegexOptions.IgnoreCase;
                var time = TimeSpan.FromSeconds(3); // a hostile page can't hang the patterns
                text = Regex.Replace(html, @"<!--.*?-->|<(script|style|noscript|svg|template|head)\b.*?</\1\s*>", " ", o, time);
                var main = Regex.Match(text, @"<(main|article)\b.*?</\1\s*>", o, time);
                if (main.Success && main.Length > 2000) text = main.Value;
                else text = Regex.Replace(text, @"<(nav|footer|aside)\b.*?</\1\s*>", " ", o, time);
                foreach (Match a in Regex.Matches(text, @"<a\b[^>]*?\shref\s*=\s*[""']([^""'#][^""']*)[""'][^>]*>(.*?)</a>", o, time))
                {
                    if (links.Count >= MaxLinks) break;
                    string label = Plain(a.Groups[2].Value);
                    if (label.Length < 3 || !Uri.TryCreate(url, WebUtility.HtmlDecode(a.Groups[1].Value), out var to) || Refuse(to) != null) continue;
                    if (links.Contains(to.AbsoluteUri)) continue;
                    links.Add(to.AbsoluteUri);
                    listed.Append("\n- ").Append(label.Length > 80 ? label.Substring(0, 80) : label).Append(": ").Append(to.AbsoluteUri);
                }
                text = Regex.Replace(text, @"</?(p|div|br|li|tr|h[1-6]|section|ul|ol|table|pre|blockquote)\b[^>]*>", "\n", o, time);
                text = WebUtility.HtmlDecode(Regex.Replace(text, "<[^>]+>", " ", o, time));
            }
            text = Regex.Replace(Regex.Replace(text, @"[^\S\n]+", " "), @"\s*\n\s*", "\n").Trim();
            int parts = Math.Max(1, (text.Length + PageChars - 1) / PageChars);
            part = Math.Max(1, Math.Min(part, parts));
            int from = (part - 1) * PageChars;
            string cut = text.Substring(from, Math.Min(PageChars, text.Length - from));
            return new Page
            {
                Text = $"Page: {url.AbsoluteUri}\nPart {part} of {parts}\n\n{(cut == "" ? "(No readable text. The page may need JavaScript.)" : cut)}"
                    + (part == 1 && links.Count > 0 ? "\n\nLinks on this page:" + listed : ""),
                Links = links,
            };
        }
    }
}
