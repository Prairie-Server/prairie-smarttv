using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Xml.Linq;
using Tizen.System;

namespace Runner
{
    // Experiment only (never merged): lists what a native app can see about
    // the panel, HDR and audio without webapis. Skips anything that looks like
    // a device identifier (DUID, serial, MAC, tizenId, uuid).
    internal static class ProbeDump
    {
        private static readonly Regex Sensitive = new Regex(
            "duid|serial|mac_?addr|macaddr|tizenid|uuid|imei|wifi.*addr|bt.*addr|password|token|secret|key_?value|cert",
            RegexOptions.IgnoreCase);

        public static List<string> Run()
        {
            var lines = new List<string>();
            void Add(string k, object v) => lines.Add(k + "=" + v);

            // 1. system_info keys from the model config files, with live values.
            foreach (var path in new[] { "/etc/config/model-config.xml", "/usr/etc/model-config.xml", "/opt/etc/model-config.xml" })
            {
                try
                {
                    if (!File.Exists(path)) { Add("cfg.missing", path); continue; }
                    var doc = XDocument.Load(path);
                    var keys = doc.Descendants().Where(e => e.Name.LocalName == "key").ToList();
                    Add("cfg.file", path + " keys=" + keys.Count);
                    foreach (var e in keys)
                    {
                        var name = (string)e.Attribute("name") ?? "";
                        var type = (string)e.Attribute("type") ?? "";
                        if (Sensitive.IsMatch(name)) continue;
                        var val = e.Value.Trim();
                        if (Sensitive.IsMatch(val) || val.Length > 120) val = val.Length > 120 ? val.Substring(0, 120) + "…" : "[skipped]";
                        Add("cfg." + name, type + ":" + val + LiveValue(name, type));
                    }
                }
                catch (Exception ex) { Add("cfg.error", path + " " + ex.GetType().Name + ": " + ex.Message); }
            }

            // 2. Samsung / TV keys that may not be in the file.
            foreach (var key in new[]
            {
                "http://tizen.org/feature/screen.width", "http://tizen.org/feature/screen.height",
                "http://tizen.org/feature/multimedia.hdr", "http://tizen.org/feature/multimedia.dolby_vision",
                "http://tizen.org/feature/multimedia.8k", "http://tizen.org/feature/display.8k",
                "http://tizen.org/system/panel.resolution", "http://tizen.org/system/platform.processor",
                "http://tizen.org/system/build.string", "http://tizen.org/system/build.date",
                "com.samsung/featureconf/product.panel_resolution", "com.samsung/featureconf/product.hdr",
                "com.samsung/featureconf/product.8k_panel", "com.samsung/featureconf/product.dolby_atmos",
                "com.samsung/featureconf/product.dolby_vision", "com.samsung/featureconf/product.chipset",
                "com.samsung/featureconf/model.year", "com.samsung/featureconf/product.uhd_panel",
            })
            {
                var lv = LiveValue(key, "");
                Add("key." + key, lv.Length > 0 ? lv : "unset");
            }

            // 3. Libraries and plugin folders whose names hint at TV APIs.
            foreach (var dir in new[] { "/usr/lib", "/usr/lib/wrt-plugins", "/usr/lib/xwalk-extensions", "/usr/lib/tizen-extensions-crosswalk",
                                        "/usr/share/wrt-plugins", "/usr/share/webapis", "/usr/lib/webapis", "/usr/apps", "/etc/config", "/opt/etc", "/usr/etc" })
            {
                try
                {
                    if (!Directory.Exists(dir)) { Add("dir.missing", dir); continue; }
                    var names = Directory.EnumerateFileSystemEntries(dir).Select(Path.GetFileName)
                        .Where(n => dir != "/usr/lib" || Regex.IsMatch(n, "product|avinfo|tvinfo|hdr|panel|webapi|wrt|xwalk|extension|capi-system|capi-media|tv-|tv_|avoc|sef|dolby|atmos|audio", RegexOptions.IgnoreCase))
                        .Where(n => !Sensitive.IsMatch(n)).OrderBy(n => n).Take(300).ToList();
                    Add("dir." + dir, names.Count + ": " + string.Join(",", names));
                }
                catch (Exception ex) { Add("dir.error", dir + " " + ex.GetType().Name); }
            }

            // 4. Any webapis*.js and how it reaches native code (extension names only).
            try
            {
                var found = new List<string>();
                foreach (var root in new[] { "/usr/share", "/usr/lib", "/usr/apps", "/opt/share", "/opt/usr/apps" })
                {
                    if (Directory.Exists(root)) Find(root, 0, found);
                }
                Add("webapis.files", found.Count + ": " + string.Join(",", found.Take(20)));
                foreach (var f in found.Take(4))
                {
                    try
                    {
                        var text = File.ReadAllText(f);
                        var hints = Regex.Matches(text, "(extension\\.[A-Za-z_.]+|xwalk\\.[A-Za-z_.]+|requireNative\\(['\"][^'\"]+|tizen\\.[A-Za-z]+Extension|native\\.[A-Za-z_]+|['\"](?:ProductInfo|AVInfo|Avinfo|productinfo|avinfo)[A-Za-z_]*['\"])")
                            .Cast<Match>().Select(m => m.Value).Distinct().Take(60);
                        Add("webapis.hints." + f, text.Length + " chars: " + string.Join(" ", hints));
                    }
                    catch (Exception ex) { Add("webapis.read." + f, ex.GetType().Name); }
                }
            }
            catch (Exception ex) { Add("webapis.error", ex.Message); }

            return lines;
        }

        private static void Find(string dir, int depth, List<string> found)
        {
            if (depth > 4 || found.Count >= 40) return;
            try
            {
                foreach (var f in Directory.EnumerateFiles(dir))
                {
                    var n = Path.GetFileName(f);
                    if (Regex.IsMatch(n, "^(webapis|productinfo|avinfo).*\\.(js|json)$", RegexOptions.IgnoreCase)) found.Add(f);
                }
                foreach (var d in Directory.EnumerateDirectories(dir)) Find(d, depth + 1, found);
            }
            catch (Exception) { }
        }

        private static string LiveValue(string key, string type)
        {
            try
            {
                if (type == "bool" || type == "")
                {
                    if (Information.TryGetValue<bool>(key, out var b)) return " | live=" + b;
                }
                if (type == "int" || type == "")
                {
                    if (Information.TryGetValue<int>(key, out var i)) return " | live=" + i;
                }
                if (type == "string" || type == "")
                {
                    if (Information.TryGetValue<string>(key, out var s) && !Sensitive.IsMatch(s ?? "")) return " | live=" + s;
                }
            }
            catch (Exception) { }
            return "";
        }
    }
}
