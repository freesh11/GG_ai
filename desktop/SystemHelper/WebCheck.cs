// "SystemHelper.exe --webcheck report.txt": the safety limits, checked by the build before anything is released.
using System;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Threading;

namespace SystemHelper
{
    static class WebCheck
    {
        public static int Run(string report)
        {
            int failed = 0;
            void Say(string line) => File.AppendAllText(report, line + Environment.NewLine);
            void Check(string what, bool ok) { if (!ok) failed++; Say((ok ? "ok    " : "FAIL  ") + what); }

            foreach (var bad in new[] { "file:///c:/windows/win.ini", "ftp://example.com/", "http://localhost/", "http://127.0.0.1/", "http://2130706433/",
                "http://192.168.1.1/", "http://10.0.0.5/", "http://172.20.0.1/", "http://169.254.169.254/", "http://[::1]/", "http://[::ffff:192.168.1.1]/",
                "http://[fe80::1]/", "http://[fd00::1]/", "http://router/", "http://nas.local/", "https://example.com:8765/", "https://me:pw@example.com/" })
                Check("blocked " + bad, Web.Refuse(new Uri(bad)) != null);
            foreach (var good in new[] { "https://example.com/a?b=1", "http://93.184.216.34/", "https://[2606:4700:4700::1111]/" })
                Check("allowed " + good, Web.Refuse(new Uri(good)) == null);

            // A public-looking name that points at this PC must be stopped when connecting.
            var listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            bool refused = false;
            try
            {
                var req = Web.Request(new Uri($"http://localtest.me:{((IPEndPoint)listener.LocalEndpoint).Port}/"));
                req.Timeout = 5000;
                var answer = req.BeginGetResponse(null, null);
                if (!answer.AsyncWaitHandle.WaitOne(5000)) req.Abort();
                req.EndGetResponse(answer).Close();
            }
            catch { refused = true; }
            Check("a name pointing at this PC never connects", refused && !listener.Pending());
            listener.Stop();

            var page = Web.Read(new Uri("https://example.com/dir/"), "<html><head><title>t</title></head><script>bad()</script><p>Fish &amp; chips</p>"
                + "<a href=\"next\">Next page</a><a href=\"http://192.168.0.1/x\">router page</a></html>", "", 1);
            Check("page text", page.Text.Contains("Fish & chips") && !page.Text.Contains("bad()"));
            Check("page links", page.Links.Count == 1 && page.Links[0] == "https://example.com/dir/next");

            var found = Web.ReadDuck("<a rel=\"nofollow\" class=\"result__a\" href=\"//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fp&amp;rut=1\">A <b>title</b></a>"
                + "<a class=\"result__snippet\" href=\"x\">The snippet</a>");
            Check("search results", found.Count == 1 && found[0].Url == "https://example.com/p" && found[0].Title == "A title" && found[0].Snippet == "The snippet");

            try { Check("opens a real page", Web.Open(new Uri("https://example.com/"), 1, CancellationToken.None).GetAwaiter().GetResult().Text.Contains("Example Domain")); }
            catch (Exception ex) { Check("opens a real page: " + ex.Message, false); }
            // Not a failure: search sites can turn a build server away.
            try { Say("note  live search gave " + Web.Search("llama.cpp", CancellationToken.None).GetAwaiter().GetResult().Count + " results"); }
            catch (Exception ex) { Say("note  live search failed: " + ex.Message); }
            return failed;
        }
    }
}
