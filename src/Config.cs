using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;

namespace MonitorIPs
{
    public class TargetConfig
    {
        public string Id { get; set; }
        public string Name { get; set; }
        public string Host { get; set; }
        public string Group { get; set; }
        public int IntervalMs { get; set; }
        public bool Paused { get; set; }

        // ---- tipo de comprobación (v1.6). Las configuraciones antiguas quedan como "ping".
        /// <summary>"ping" | "tcp" | "http"</summary>
        public string Check { get; set; }
        /// <summary>Puerto para "tcp".</summary>
        public int Port { get; set; }
        /// <summary>URL completa para "http" (http:// o https://). Host guarda su nombre de equipo.</summary>
        public string Url { get; set; }
        /// <summary>Códigos HTTP válidos, p. ej. "200-399" o "200,301-302".</summary>
        public string Expect { get; set; }
        /// <summary>Texto que debe aparecer en la respuesta web (opcional).</summary>
        public string Keyword { get; set; }
        /// <summary>Aceptar certificados HTTPS no válidos (equipos internos con certificado propio).</summary>
        public bool Insecure { get; set; }
        /// <summary>Tiempo de espera propio en ms; 0 = predeterminado según el tipo.</summary>
        public int TimeoutMs { get; set; }
        /// <summary>Latencia alta propia en ms (tarjeta en ámbar); 0 = valor general.</summary>
        public int HighLatencyMs { get; set; }
        /// <summary>Fallos seguidos propios para considerarla caída; 0 = valor general.</summary>
        public int DownAfter { get; set; }

        public TargetConfig()
        {
            Id = Guid.NewGuid().ToString("N").Substring(0, 10);
            Name = "";
            Host = "";
            Group = "";
            IntervalMs = 1000;
            Check = "ping";
            Url = "";
            Expect = "200-399";
            Keyword = "";
            Insecure = true;
        }

        /// <summary>Corrige valores y deja Host coherente con la URL. Lanza ArgumentException si no es válido.</summary>
        public void NormalizeCheck()
        {
            Check = (Check ?? "ping").Trim().ToLowerInvariant();
            if (Check != "tcp" && Check != "http") Check = "ping";
            if (Name == null) Name = "";
            if (Group == null) Group = "";
            if (Keyword == null) Keyword = "";
            if (string.IsNullOrWhiteSpace(Expect)) Expect = "200-399";
            if (TimeoutMs < 0) TimeoutMs = 0;
            if (TimeoutMs > 60000) TimeoutMs = 60000;
            if (HighLatencyMs < 0) HighLatencyMs = 0;
            if (HighLatencyMs > 60000) HighLatencyMs = 60000;
            if (DownAfter < 0) DownAfter = 0;
            if (DownAfter > 50) DownAfter = 50;
            if (Check == "http")
            {
                Uri u;
                string url = (Url ?? "").Trim();
                if (url.Length > 0 && url.IndexOf("://", StringComparison.Ordinal) < 0) url = "http://" + url;
                if (!Uri.TryCreate(url, UriKind.Absolute, out u) || (u.Scheme != "http" && u.Scheme != "https"))
                    throw new ArgumentException("URL no válida (usa http://… o https://…)");
                Url = u.ToString();
                Host = u.Host;
                Port = u.Port;
                if (IntervalMs < 5000) IntervalMs = 5000;
            }
            else
            {
                Url = Url ?? "";
                if (Check == "tcp")
                {
                    if (Port < 1 || Port > 65535) throw new ArgumentException("Puerto no válido (1-65535)");
                    if (IntervalMs < 2000) IntervalMs = 2000;
                }
                else Port = 0;
            }
        }

        /// <summary>Clave para detectar duplicados: el mismo host puede tener ping y varios puertos.</summary>
        [ScriptIgnore]
        public string Key
        {
            get
            {
                if (Check == "http") return "http|" + (Url ?? "").ToLowerInvariant();
                if (Check == "tcp") return "tcp|" + (Host ?? "").ToLowerInvariant() + "|" + Port;
                return "ping|" + (Host ?? "").ToLowerInvariant();
            }
        }

        /// <summary>Descripción corta: "Ping", "RDP 3389", "HTTPS".</summary>
        [ScriptIgnore]
        public string CheckLabel
        {
            get
            {
                if (Check == "http") return Url.StartsWith("https", StringComparison.OrdinalIgnoreCase) ? "HTTPS" : "HTTP";
                if (Check == "tcp") { string n = Ports.Name(Port); return n == null ? "TCP " + Port : n + " " + Port; }
                return "Ping";
            }
        }
    }

    /// <summary>Puertos TCP conocidos (nombres para mostrar y lista de detección).</summary>
    public static class Ports
    {
        public static readonly int[] Common = { 21, 22, 23, 25, 53, 80, 110, 135, 139, 143, 443, 445, 1433, 3306, 3389, 5432, 5900, 8080, 8443, 9100 };

        public static string Name(int port)
        {
            switch (port)
            {
                case 21: return "FTP"; case 22: return "SSH"; case 23: return "Telnet"; case 25: return "SMTP";
                case 53: return "DNS"; case 80: return "HTTP"; case 110: return "POP3"; case 135: return "RPC";
                case 139: return "NetBIOS"; case 143: return "IMAP"; case 443: return "HTTPS"; case 445: return "SMB";
                case 1433: return "SQL Server"; case 3306: return "MySQL"; case 3389: return "RDP"; case 5432: return "PostgreSQL";
                case 5900: return "VNC"; case 8080: return "HTTP-alt"; case 8443: return "HTTPS-alt"; case 9100: return "Impresora";
                default: return null;
            }
        }
    }

    public class TrashItem
    {
        public TargetConfig Target { get; set; }
        public long DeletedAt { get; set; } // unix ms
    }

    /// <summary>Chat de Telegram que recibe los avisos (privado o grupo).</summary>
    public class TelegramChat
    {
        public string Id { get; set; }
        public string Name { get; set; }
    }

    public class AppConfig
    {
        public const int TrashDays = 30;
        public List<TargetConfig> Targets { get; set; }
        public List<TrashItem> Trash { get; set; }
        public int TimeoutMs { get; set; }
        public int DownAfter { get; set; }
        public int HighLatencyMs { get; set; }
        public bool Sound { get; set; }
        public bool Notify { get; set; }
        public string Theme { get; set; }
        public bool ShowEvents { get; set; }
        /// <summary>Al cerrar la ventana el monitor sigue en la bandeja (si es false, cerrar = salir).</summary>
        public bool CloseToTray { get; set; }
        /// <summary>Ya se mostró el aviso "sigue vigilando en la bandeja".</summary>
        public bool TrayHintShown { get; set; }
        /// <summary>Días de historial por minuto que se conservan (history\).</summary>
        public int HistoryDays { get; set; }
        /// <summary>Buscar versiones nuevas en GitHub Releases (al arrancar y cada 24 h).</summary>
        public bool UpdateCheck { get; set; }
        /// <summary>Versión que el usuario decidió omitir ("Omitir esta versión").</summary>
        public string SkippedVersion { get; set; }
        /// <summary>Vista principal: "cards" (tarjetas) o "list" (lista compacta).</summary>
        public string View { get; set; }
        /// <summary>Orden de la vista de lista: "" (el de siempre) o "campo:asc|desc" (name, lat, state, loss).</summary>
        public string ListSort { get; set; }
        /// <summary>Se cerró en modo pantalla (NOC): al reabrir vuelve a ese modo.</summary>
        public bool ScreenMode { get; set; }
        /// <summary>Último título usado en el informe PDF.</summary>
        public string ReportTitle { get; set; }
        /// <summary>Abrir el informe PDF al terminar de generarlo.</summary>
        public bool ReportOpenAfter { get; set; }
        /// <summary>Al exportar, preguntar dónde guardar ("Guardar como"); si es false, se guarda directo en exports\.</summary>
        public bool AskSaveLocation { get; set; }
        /// <summary>Última carpeta elegida en "Guardar como" (vacío = carpeta de exportes).</summary>
        public string LastExportDir { get; set; }

        // ---- avisos por Telegram
        public bool TelegramEnabled { get; set; }
        /// <summary>Token del bot cifrado con DPAPI (usuario actual de Windows), en base64. Nunca en claro.</summary>
        public string TelegramTokenEnc { get; set; }
        /// <summary>Nombre del bot (@usuario), sólo para mostrarlo.</summary>
        public string TelegramBot { get; set; }
        public List<TelegramChat> TelegramChats { get; set; }
        public bool TelegramDown { get; set; }
        public bool TelegramUp { get; set; }
        public bool TelegramCert { get; set; }
        /// <summary>Sólo avisar si la caída dura al menos estos minutos (0 = al instante).</summary>
        public int TelegramMinDownMin { get; set; }
        public bool TelegramAllGroups { get; set; }
        /// <summary>Grupos que avisan cuando TelegramAllGroups es false ("" = sin grupo).</summary>
        public List<string> TelegramGroups { get; set; }
        /// <summary>Horas de silencio "HH:mm" (vacío = sin silencio): los avisos llegan sin sonido.</summary>
        public string TelegramQuietFrom { get; set; }
        public string TelegramQuietTo { get; set; }

        public AppConfig()
        {
            Targets = new List<TargetConfig>();
            Trash = new List<TrashItem>();
            TimeoutMs = 1000;
            DownAfter = 3;
            HighLatencyMs = 100;
            Sound = true;
            Notify = true;
            Theme = "dark";
            ShowEvents = true;
            CloseToTray = true;
            HistoryDays = 90;
            UpdateCheck = true;
            SkippedVersion = "";
            View = "cards";
            ListSort = "";
            ReportTitle = "";
            ReportOpenAfter = true; AskSaveLocation = true; LastExportDir = "";
            TelegramTokenEnc = ""; TelegramBot = "";
            TelegramChats = new List<TelegramChat>();
            TelegramDown = true; TelegramUp = true; TelegramCert = true;
            TelegramAllGroups = true; TelegramGroups = new List<string>();
            TelegramQuietFrom = ""; TelegramQuietTo = "";
        }

        public static bool IsHhMm(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            var p = s.Split(':'); int h, m;
            return p.Length == 2 && int.TryParse(p[0], out h) && int.TryParse(p[1], out m) && h >= 0 && h < 24 && m >= 0 && m < 60;
        }

        public void Normalize()
        {
            // También se llama desde los hilos de la API mientras el motor añade, quita o edita comprobaciones:
            // se toma el mismo cerrojo que usan el motor y Store.Save.
            lock (this)
            {
                if (Targets == null) Targets = new List<TargetConfig>();
                if (Trash == null) Trash = new List<TrashItem>();
                PurgeExpiredTrash();
                if (TimeoutMs < 200) TimeoutMs = 200;
                if (TimeoutMs > 10000) TimeoutMs = 10000;
                if (DownAfter < 1) DownAfter = 1;
                if (DownAfter > 50) DownAfter = 50;
                if (HighLatencyMs < 1) HighLatencyMs = 1;
                if (HistoryDays == 0) HistoryDays = 90;          // config antigua sin el campo
                if (HistoryDays < 7) HistoryDays = 7;
                if (HistoryDays > 365) HistoryDays = 365;
                if (Theme != "light") Theme = "dark";
                if (View != "list") View = "cards";
                if (TelegramTokenEnc == null) TelegramTokenEnc = "";
                if (TelegramBot == null) TelegramBot = "";
                if (TelegramChats == null) TelegramChats = new List<TelegramChat>();
                TelegramChats = TelegramChats.Where(c => c != null && !string.IsNullOrWhiteSpace(c.Id)).ToList();
                if (TelegramGroups == null) TelegramGroups = new List<string>();
                if (TelegramMinDownMin < 0) TelegramMinDownMin = 0;
                if (TelegramMinDownMin > 1440) TelegramMinDownMin = 1440;
                if (!IsHhMm(TelegramQuietFrom) || !IsHhMm(TelegramQuietTo)) { TelegramQuietFrom = ""; TelegramQuietTo = ""; }
                if (ListSort == null || !System.Text.RegularExpressions.Regex.IsMatch(ListSort, "^(name|lat|state|loss):(asc|desc)$")) ListSort = "";
                foreach (var t in Targets)
                {
                    if (string.IsNullOrEmpty(t.Id)) t.Id = Guid.NewGuid().ToString("N").Substring(0, 10);
                    if (t.Name == null) t.Name = "";
                    if (t.Group == null) t.Group = "";
                    if (t.Host == null) t.Host = "";
                    if (t.IntervalMs < 250) t.IntervalMs = 250;
                    if (t.IntervalMs > 600000) t.IntervalMs = 600000;
                    try { t.NormalizeCheck(); } catch { t.Check = "ping"; t.Port = 0; } // dato corrupto: se vigila por ping
                }
            }
        }

        /// <summary>Borra definitivamente lo que lleva más de 30 días en la papelera. Devuelve true si quitó algo.</summary>
        public bool PurgeExpiredTrash()
        {
            long limit = Util.NowMs() - TrashDays * 86400000L;
            return Trash.RemoveAll(x => x == null || x.Target == null || x.DeletedAt < limit) > 0;
        }
    }

    /// <summary>Carga/guarda config.json y escribe los logs CSV. Todo junto al .exe (portable).</summary>
    public static class Store
    {
        public static string DataDir;
        public static string ConfigPath;
        public static string LogsDir;
        public static string ExportsDir;
        public static string HistoryDir;
        static readonly object fileLock = new object();
        static readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = int.MaxValue };

        /// <summary>Marcador que deja el instalador junto al .exe: indica versión instalada (no portable).</summary>
        public const string InstalledMarker = "installed.mode";

        public static bool Installed { get; private set; }

        /// <summary>
        /// Portable: datos junto al .exe. Instalado (existe installed.mode) o carpeta sin permiso de escritura:
        /// datos en %APPDATA%\MonitorIPs, para que sobrevivan a actualizaciones y desinstalación.
        /// </summary>
        public static void Init()
        {
            string exeDir = AppDomain.CurrentDomain.BaseDirectory;
            Installed = File.Exists(Path.Combine(exeDir, InstalledMarker));
            DataDir = !Installed && IsWritable(exeDir)
                ? exeDir
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MonitorIPs");
            Directory.CreateDirectory(DataDir);
            ConfigPath = Path.Combine(DataDir, "config.json");
            LogsDir = Path.Combine(DataDir, "logs");
            ExportsDir = Path.Combine(DataDir, "exports");
            HistoryDir = Path.Combine(DataDir, "history");
        }

        static bool IsWritable(string dir)
        {
            try
            {
                string probe = Path.Combine(dir, ".write-test-" + Guid.NewGuid().ToString("N"));
                File.WriteAllText(probe, "x");
                File.Delete(probe);
                return true;
            }
            catch { return false; }
        }

        /// <summary>No se pudo leer config.json (bloqueado o sin permiso): no se toca el archivo y no se arranca.</summary>
        public class ConfigUnavailableException : Exception
        {
            public ConfigUnavailableException(string message, Exception inner) : base(message, inner) { }
        }

        // ---- avisos para el usuario (bandeja y ventana) y registro de errores internos
        static readonly object warnLock = new object();
        static string warning;
        static int warningSeq;
        static long lastSaveWarnAt;
        /// <summary>Se dispara (en cualquier hilo) cada vez que hay un aviso nuevo para el usuario.</summary>
        public static event Action<string> Warned;

        /// <summary>Último aviso y su número (la UI muestra cada número una vez).</summary>
        public static Dictionary<string, object> WarningState()
        {
            lock (warnLock) return new Dictionary<string, object> { { "seq", warningSeq }, { "text", warning } };
        }

        static void Warn(string text)
        {
            lock (warnLock) { warning = text; warningSeq++; }
            LogError(text);
            var h = Warned;
            if (h != null) try { h(text); } catch { }
        }

        /// <summary>Registra un error interno en logs\errores.log (se rota al pasar de 1 MB).</summary>
        public static void LogError(string text)
        {
            try
            {
                if (string.IsNullOrEmpty(LogsDir)) return;
                Directory.CreateDirectory(LogsDir);
                string path = Path.Combine(LogsDir, "errores.log");
                lock (warnLock)
                {
                    var fi = new FileInfo(path);
                    if (fi.Exists && fi.Length > 1024 * 1024)
                    {
                        string old = path + ".1";
                        if (File.Exists(old)) File.Delete(old);
                        File.Move(path, old);
                    }
                    File.AppendAllText(path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + text + "\r\n", new UTF8Encoding(false));
                }
            }
            catch { }
        }

        /// <summary>Ruta de la última copia buena de config.json (la deja cada guardado).</summary>
        public static string BackupPath { get { return ConfigPath + ".bak"; } }

        /// <summary>
        /// true cuando config.json contiene una configuración válida (leída o escrita por el programa).
        /// Si no lo es, el siguiente guardado no la usa como copia de seguridad, para no pisar la última buena.
        /// </summary>
        static bool currentIsGood;

        /// <summary>
        /// Carga config.json.
        /// - No existe: primer arranque, con dos ejemplos públicos.
        /// - Bloqueado o sin permiso (antivirus, OneDrive…): reintenta unos segundos y, si sigue igual, lanza
        ///   ConfigUnavailableException sin tocar nada (el programa no arranca y lo explica).
        /// - Dañado (JSON no válido): lo guarda aparte con fecha, carga la última copia buena (config.json.bak) o,
        ///   si no la hay, los ejemplos, y avisa al usuario con la ruta de la copia.
        /// </summary>
        public static AppConfig Load()
        {
            if (!File.Exists(ConfigPath))
            {
                // Primer arranque (o el usuario lo borró para empezar de cero): ejemplos, como siempre.
                currentIsGood = false;
                var first = Defaults();
                first.Normalize();
                return first;
            }

            string text = ReadWithRetry(ConfigPath);
            AppConfig cfg = null;
            Exception parseError = null;
            try { cfg = json.Deserialize<AppConfig>(text); }
            catch (Exception ex) { parseError = ex; }
            if (cfg == null && parseError == null && text.Trim().Length > 0) parseError = new FormatException("contenido vacío o nulo");

            if (cfg != null)
            {
                currentIsGood = true;
                cfg.Normalize();
                return cfg;
            }

            // Archivo dañado (o vacío): se conserva aparte, con fecha, antes de que nada lo sobrescriba.
            currentIsGood = false;
            string saved = ConfigPath + ".danado-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + ".bak";
            try { File.Copy(ConfigPath, saved, false); }
            catch (Exception ex)
            {
                throw new ConfigUnavailableException("config.json está dañado y no se pudo guardar una copia antes de repararlo (" +
                    ex.Message + "). No se ha modificado nada:\n" + ConfigPath, ex);
            }
            string why = parseError != null ? parseError.Message : "archivo vacío";
            var backup = TryLoadBackup();
            if (backup != null)
            {
                Warn("config.json estaba dañado (" + why + "). Se cargó la última copia buena y el archivo dañado se guardó como " +
                    Path.GetFileName(saved) + " en " + DataDir + ".");
                return backup;
            }
            Warn("config.json estaba dañado (" + why + ") y no había copia buena: se empieza con los ejemplos. El archivo dañado se guardó como " +
                Path.GetFileName(saved) + " en " + DataDir + ".");
            var def = Defaults();
            def.Normalize();
            return def;
        }

        static AppConfig Defaults()
        {
            var cfg = new AppConfig();
            // Primer arranque: dos ejemplos públicos para ver el monitor funcionando (se pueden borrar).
            cfg.Targets.Add(new TargetConfig { Name = "Google DNS", Host = "8.8.8.8", Group = "Ejemplos" });
            cfg.Targets.Add(new TargetConfig { Name = "Cloudflare DNS", Host = "1.1.1.1", Group = "Ejemplos" });
            return cfg;
        }

        static AppConfig TryLoadBackup()
        {
            try
            {
                if (!File.Exists(BackupPath)) return null;
                var cfg = json.Deserialize<AppConfig>(ReadWithRetry(BackupPath));
                if (cfg == null) return null;
                cfg.Normalize();
                return cfg;
            }
            catch (Exception ex) { LogError("No se pudo leer " + BackupPath + ": " + ex.Message); return null; }
        }

        /// <summary>Lee el archivo reintentando durante unos segundos si otro programa lo tiene abierto.</summary>
        static string ReadWithRetry(string path)
        {
            Exception last = null;
            for (int i = 0; i < 6; i++)
            {
                try { return File.ReadAllText(path, Encoding.UTF8); }
                catch (FileNotFoundException) { throw; }
                catch (IOException ex) { last = ex; }
                catch (UnauthorizedAccessException ex) { last = ex; }
                System.Threading.Thread.Sleep(250 * (i + 1));
            }
            throw new ConfigUnavailableException("No se pudo leer " + Path.GetFileName(path) + ": otro programa lo tiene abierto o no hay permiso (" +
                last.Message + ").\n\nNo se ha modificado nada. Cierra el programa que lo usa (antivirus, OneDrive, un editor…) y vuelve a abrir el Monitor de IPs.\n\n" + path, last);
        }

        /// <summary>
        /// Guarda config.json de forma segura: serializa con cfg bloqueado (otros hilos la modifican),
        /// escribe un .tmp en disco y lo pone en lugar del original de forma atómica (File.Replace), dejando el
        /// anterior como config.json.bak (última copia buena). Si falla, lo registra y avisa (como mucho cada 10 min).
        /// Orden de bloqueo siempre cfg -> fileLock (nunca al revés) para evitar interbloqueos.
        /// </summary>
        public static bool Save(AppConfig cfg)
        {
            string text;
            try
            {
                lock (cfg) text = PrettyJson(json.Serialize(cfg));
            }
            catch (Exception ex) { SaveFailed(ex); return false; }
            lock (fileLock)
            {
                string tmp = ConfigPath + ".tmp";
                Exception last = null;
                for (int i = 0; i < 3; i++)
                {
                    try
                    {
                        WriteDurable(tmp, text);
                        if (File.Exists(ConfigPath))
                        {
                            // Sólo se usa como copia de seguridad un config.json que se sabe válido.
                            if (currentIsGood) File.Replace(tmp, ConfigPath, BackupPath, true);
                            else File.Replace(tmp, ConfigPath, null, true);
                        }
                        else File.Move(tmp, ConfigPath);
                        currentIsGood = true;
                        return true;
                    }
                    catch (Exception ex) { last = ex; }
                    System.Threading.Thread.Sleep(200 * (i + 1));
                }
                try { if (File.Exists(tmp)) File.Delete(tmp); } catch { }
                SaveFailed(last);
                return false;
            }
        }

        static void WriteDurable(string path, string text)
        {
            byte[] data = new UTF8Encoding(false).GetBytes(text);
            using (var fs = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough))
            {
                fs.Write(data, 0, data.Length);
                fs.Flush(true);
            }
        }

        static void SaveFailed(Exception ex)
        {
            string text = "No se pudieron guardar los cambios de la configuración: " + (ex != null ? ex.Message : "error desconocido") + " (" + ConfigPath + ")";
            long now = Util.NowMs();
            bool notify;
            lock (warnLock) { notify = now - lastSaveWarnAt > 10 * 60 * 1000; if (notify) lastSaveWarnAt = now; }
            if (notify) Warn(text); else LogError(text);
        }

        public static void LogEvent(MonitorEvent ev)
        {
            lock (fileLock)
            {
                try
                {
                    Directory.CreateDirectory(LogsDir);
                    DateTime local = Util.FromUnixMs(ev.T);
                    string path = Path.Combine(LogsDir, "eventos-" + local.ToString("yyyy-MM-dd") + ".csv");
                    bool isNew = !File.Exists(path);
                    using (var w = new StreamWriter(path, true, new UTF8Encoding(true)))
                    {
                        if (isNew) w.WriteLine("Fecha;Hora;Nombre;Host;Evento;Duracion_s;Detalle");
                        w.WriteLine(Util.Csv(local.ToString("yyyy-MM-dd"), local.ToString("HH:mm:ss"), ev.Name, ev.Host,
                            Util.EventLabel(ev.Type), ev.Duration > 0 ? ((long)ev.Duration).ToString() : "", ev.Detail));
                    }
                }
                catch { }
            }
        }

        /// <summary>Indentado simple para que config.json sea editable a mano.</summary>
        static string PrettyJson(string src)
        {
            var sb = new StringBuilder();
            int indent = 0;
            bool inStr = false;
            for (int i = 0; i < src.Length; i++)
            {
                char c = src[i];
                if (inStr)
                {
                    sb.Append(c);
                    if (c == '\\' && i + 1 < src.Length) { sb.Append(src[++i]); continue; }
                    if (c == '"') inStr = false;
                    continue;
                }
                switch (c)
                {
                    case '"': inStr = true; sb.Append(c); break;
                    case '{':
                    case '[':
                        sb.Append(c);
                        if (i + 1 < src.Length && (src[i + 1] == '}' || src[i + 1] == ']')) { sb.Append(src[++i]); break; }
                        indent++; sb.Append("\r\n").Append(' ', indent * 2); break;
                    case '}':
                    case ']':
                        indent--; sb.Append("\r\n").Append(' ', indent * 2).Append(c); break;
                    case ',': sb.Append(c).Append("\r\n").Append(' ', indent * 2); break;
                    case ':': sb.Append(": "); break;
                    default: sb.Append(c); break;
                }
            }
            return sb.ToString();
        }
    }

    public static class Util
    {
        static readonly DateTime Epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        static readonly System.Globalization.CultureInfo CsvCulture = System.Globalization.CultureInfo.GetCultureInfo("es-ES");
        static readonly char[] CsvSpecial = { ';', '"', '\n', '\r' };

        /// <summary>32 bytes de datos, igual que ping.exe de Windows (abcdefghijklmnopqrstuvwabcdefghi).</summary>
        public static readonly byte[] PingPayload = Enumerable.Range(0, 32).Select(i => (byte)('a' + i % 23)).ToArray();

        public static long NowMs() { return (long)(DateTime.UtcNow - Epoch).TotalMilliseconds; }
        public static DateTime FromUnixMs(long ms) { return Epoch.AddMilliseconds(ms).ToLocalTime(); }

        public static string Csv(params object[] cells)
        {
            var sb = new StringBuilder();
            for (int i = 0; i < cells.Length; i++)
            {
                if (i > 0) sb.Append(';');
                string s = cells[i] == null ? "" : Convert.ToString(cells[i], CsvCulture);
                if (s.IndexOfAny(CsvSpecial) >= 0) s = "\"" + s.Replace("\"", "\"\"") + "\"";
                sb.Append(s);
            }
            return sb.ToString();
        }

        /// <summary>DNS inverso con límite de tiempo (null si no hay nombre o tarda demasiado).</summary>
        public static string ReverseDns(string ip, int timeoutMs)
        {
            try
            {
                var ar = System.Net.Dns.BeginGetHostEntry(ip, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(timeoutMs)) return null;
                var entry = System.Net.Dns.EndGetHostEntry(ar);
                return string.IsNullOrEmpty(entry.HostName) || entry.HostName == ip ? null : entry.HostName;
            }
            catch { return null; }
        }

        /// <summary>Escapa texto para HTML (informe PDF y mensajes de Telegram).</summary>
        public static string Html(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;").Replace("\"", "&quot;").Replace("'", "&#39;");
        }

        /// <summary>Duración legible: "12 s", "4 min 12 s", "2 h", "1 h 5 min", "3 d 4 h" (omite las unidades a cero).</summary>
        public static string FormatDuration(double seconds)
        {
            var t = TimeSpan.FromSeconds(Math.Max(0, seconds));
            if (t.TotalDays >= 1) return (int)t.TotalDays + " d" + (t.Hours > 0 ? " " + t.Hours + " h" : "");
            if (t.TotalHours >= 1) return (int)t.TotalHours + " h" + (t.Minutes > 0 ? " " + t.Minutes + " min" : "");
            if (t.TotalMinutes >= 1) return t.Minutes + " min" + (t.Seconds > 0 ? " " + t.Seconds + " s" : "");
            return t.Seconds + " s";
        }

        /// <summary>Variable de entorno para pruebas (MONITORIPS_NOPDF, MONITORIPS_TG_API); null si no está definida.</summary>
        public static string TestHook(string name)
        {
            string v = Environment.GetEnvironmentVariable("MONITORIPS_" + name);
            return string.IsNullOrEmpty(v) ? null : v;
        }

        public static string EventLabel(string type)
        {
            switch (type)
            {
                case "down": return "CAIDA";
                case "up": return "RECUPERADA";
                case "added": return "AGREGADA";
                case "removed": return "ELIMINADA";
                case "paused": return "PAUSADA";
                case "resumed": return "REANUDADA";
                case "restored": return "RESTAURADA";
                case "cleared": return "LIMPIEZA";
                case "scan": return "ESCANEO";
                default: return type;
            }
        }
    }
}
