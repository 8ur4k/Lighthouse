import Foundation

/// Built-in knowledge about common macOS processes: what they are, why they may be busy, and whether
/// it is safe to stop them. This is the offline "brain" used when AI is not configured.
struct ProcessKnowledge {
    let friendly: String
    let summary: String
    let busyReason: String?
    let safety: Safety
    enum Safety { case critical, system, safeToQuit }
}

enum KnownProcesses {
    static let table: [String: ProcessKnowledge] = [
        "io.watchtower.dpi": .init(friendly: "DPI Bypass servisi", summary: "Watchtower'ın DPI Bypass servisi: web bağlantılarını internet engellerini aşacak şekilde iletir ve DNS sorgularını şifreler.",
                                   busyReason: "Yoğun indirme ya da video izlerken uygulamaların trafiğini taşıdığı için kaynak kullanır.", safety: .critical),
        "kernel_task": .init(friendly: "Çekirdek (kernel_task)", summary: "macOS çekirdeği. Donanım, bellek ve sürücüleri yönetir.",
                             busyReason: "Yüksek CPU genellikle aşırı ısınmayı önlemek için yapılan termal kısıtlamadır; bilgisayar soğuyunca düşer.", safety: .critical),
        "launchd": .init(friendly: "launchd (sistem başlatıcı)", summary: "Tüm süreçlerin atası; servisleri başlatır ve yönetir.", busyReason: nil, safety: .critical),
        "WindowServer": .init(friendly: "Pencere Sunucusu", summary: "Ekrana çizilen her şeyi (pencereler, animasyonlar) yönetir.",
                              busyReason: "Çok sayıda pencere, yüksek çözünürlüklü/çoklu ekran veya animasyonlu içerik CPU/GPU kullanımını artırır.", safety: .critical),
        "loginwindow": .init(friendly: "Oturum Penceresi", summary: "Kullanıcı oturumunu yönetir. Sonlandırılırsa oturum kapanır.", busyReason: nil, safety: .critical),
        "mds": .init(friendly: "Spotlight (meta veri sunucusu)", summary: "Spotlight arama dizinini yönetir.", busyReason: "Yeni dosyalar eklendiğinde veya güncelleme sonrası dizinleme yapar; geçicidir.", safety: .system),
        "mds_stores": .init(friendly: "Spotlight dizin deposu", summary: "Spotlight dizin veritabanını günceller.", busyReason: "Dosya kopyalama, yeni disk bağlama veya sistem güncellemesinden sonra yoğun çalışır; birkaç dakika–saat sürebilir.", safety: .system),
        "mdworker_shared": .init(friendly: "Spotlight çalışanı", summary: "Dosyaların içeriğini Spotlight için okur.", busyReason: "Çok sayıda yeni dosya (ör. indirmeler, proje klasörleri) varken artar.", safety: .system),
        "mdworker": .init(friendly: "Spotlight çalışanı", summary: "Dosya içeriklerini Spotlight için dizinler.", busyReason: nil, safety: .system),
        "corespotlightd": .init(friendly: "Core Spotlight", summary: "Uygulama içi içeriklerin (Notlar, Mail...) aranabilir olmasını sağlar.", busyReason: nil, safety: .system),
        "photoanalysisd": .init(friendly: "Fotoğraf analizi", summary: "Fotoğraflar kitaplığındaki yüzleri ve nesneleri analiz eder.", busyReason: "Çok fotoğraf eklendiğinde, Mac boşta ve prizdeyken yoğun çalışır.", safety: .system),
        "mediaanalysisd": .init(friendly: "Medya analizi", summary: "Fotoğraf/video içeriklerini (metin tanıma, sahne algılama) analiz eder.", busyReason: "Geçicidir; analiz bitince durur.", safety: .system),
        "bird": .init(friendly: "iCloud Drive eşitleme", summary: "iCloud Drive dosyalarını eşitler.", busyReason: "Büyük dosyalar yüklenirken/indirilirken ağ ve CPU kullanır.", safety: .system),
        "cloudd": .init(friendly: "iCloud servisleri", summary: "CloudKit verilerini (Notlar, Fotoğraflar, uygulama verileri) eşitler.", busyReason: "Eşitleme sırasında yoğun ağ trafiği oluşturabilir.", safety: .system),
        "nsurlsessiond": .init(friendly: "Arka plan indirme servisi", summary: "Uygulamalar adına arka planda dosya indirir/yükler (güncellemeler, podcast, iCloud).", busyReason: "Başka bir uygulama adına büyük indirme yapıyor olabilir.", safety: .system),
        "softwareupdated": .init(friendly: "Yazılım Güncelleme", summary: "macOS güncellemelerini denetler ve indirir.", busyReason: "Güncelleme indirirken yoğun ağ kullanır.", safety: .system),
        "backupd": .init(friendly: "Time Machine", summary: "Time Machine yedeklemesi yapar.", busyReason: "Yedekleme sırasında disk ve CPU kullanır.", safety: .system),
        "XprotectService": .init(friendly: "XProtect (kötü amaçlı yazılım taraması)", summary: "Apple'ın yerleşik kötü amaçlı yazılım tarayıcısı.", busyReason: "Yeni uygulama/dosya açıldığında tarama yapar.", safety: .system),
        "XProtect": .init(friendly: "XProtect", summary: "Apple'ın yerleşik kötü amaçlı yazılım koruması.", busyReason: nil, safety: .system),
        "syspolicyd": .init(friendly: "Gatekeeper", summary: "Uygulamaların imza ve noter onayını doğrular.", busyReason: "Yeni indirilen uygulamalar ilk açılışta doğrulanır.", safety: .system),
        "trustd": .init(friendly: "Sertifika doğrulama", summary: "SSL ve kod imzası sertifikalarını doğrular.", busyReason: nil, safety: .system),
        "mDNSResponder": .init(friendly: "DNS çözümleyici", summary: "Alan adlarını IP adreslerine çevirir; Bonjour hizmetlerini yönetir.", busyReason: "Çok sayıda DNS sorgusu yapan bir uygulama olabilir.", safety: .critical),
        "apsd": .init(friendly: "Apple Push bildirimleri", summary: "Apple anlık bildirim bağlantısını açık tutar.", busyReason: nil, safety: .system),
        "coreaudiod": .init(friendly: "Ses sistemi", summary: "Tüm ses giriş/çıkışını yönetir.", busyReason: nil, safety: .critical),
        "bluetoothd": .init(friendly: "Bluetooth", summary: "Bluetooth bağlantılarını yönetir.", busyReason: nil, safety: .system),
        "airportd": .init(friendly: "Wi-Fi servisi", summary: "Wi-Fi bağlantısını yönetir.", busyReason: "Ağ taraması veya bağlantı sorunları sırasında artar.", safety: .system),
        "configd": .init(friendly: "Ağ yapılandırması", summary: "Ağ ayarlarını ve arayüzleri yönetir.", busyReason: nil, safety: .critical),
        "symptomsd": .init(friendly: "Ağ teşhis servisi", summary: "Ağ kullanım istatistiklerini toplar.", busyReason: nil, safety: .system),
        "rapportd": .init(friendly: "Süreklilik (Continuity)", summary: "Yakındaki Apple cihazlarıyla iletişim (Handoff, AirDrop keşfi).", busyReason: nil, safety: .system),
        "sharingd": .init(friendly: "Paylaşım (AirDrop)", summary: "AirDrop ve paylaşım özelliklerini yönetir.", busyReason: nil, safety: .system),
        "ContinuityCaptureAgent": .init(friendly: "Süreklilik Kamerası", summary: "iPhone'u Mac için kamera olarak kullanmayı sağlar.", busyReason: "iPhone kamerası kullanılırken yerel ağda yoğun görüntü trafiği oluşturur.", safety: .system),
        "UniversalControl": .init(friendly: "Evrensel Denetim", summary: "Aynı klavye/fareyle iPad ve diğer Mac'leri kontrol etmeyi sağlar.", busyReason: nil, safety: .system),
        "suggestd": .init(friendly: "Siri Önerileri", summary: "Mail, Mesajlar gibi verilerden öneriler üretir.", busyReason: "Yeni veri geldiğinde analiz yapar.", safety: .system),
        "knowledge-agent": .init(friendly: "Bilgi ajanı", summary: "Kullanım verilerinden öneriler için bilgi toplar.", busyReason: nil, safety: .system),
        "fileproviderd": .init(friendly: "Dosya sağlayıcı", summary: "iCloud Drive, Dropbox, OneDrive gibi bulut klasörlerini yönetir.", busyReason: "Bulut eşitlemesi sırasında artar.", safety: .system),
        "secd": .init(friendly: "Anahtar Zinciri", summary: "Şifreleri ve sertifikaları güvenli şekilde yönetir.", busyReason: nil, safety: .critical),
        "accountsd": .init(friendly: "Hesaplar", summary: "İnternet hesaplarını yönetir.", busyReason: nil, safety: .system),
        "logd": .init(friendly: "Sistem günlüğü", summary: "Sistem günlüklerini kaydeder.", busyReason: "Bir uygulama aşırı günlük yazıyor olabilir.", safety: .critical),
        "powerd": .init(friendly: "Güç yönetimi", summary: "Uyku/uyanma ve enerji yönetimi.", busyReason: nil, safety: .critical),
        "distnoted": .init(friendly: "Bildirim dağıtıcı", summary: "Süreçler arası bildirimleri iletir.", busyReason: nil, safety: .system),
        "cfprefsd": .init(friendly: "Tercihler servisi", summary: "Uygulama ayarlarını okur/yazar.", busyReason: "Bir uygulama ayarlarını çok sık değiştiriyor olabilir.", safety: .system),
        "Dock": .init(friendly: "Dock", summary: "Dock, Mission Control ve Launchpad.", busyReason: nil, safety: .system),
        "Finder": .init(friendly: "Finder", summary: "Dosya yöneticisi ve masaüstü.", busyReason: "Büyük klasörlerin önizlemeleri veya ağ diskleri yavaşlatabilir.", safety: .safeToQuit),
        "SystemUIServer": .init(friendly: "Menü çubuğu", summary: "Menü çubuğundaki sistem simgeleri.", busyReason: nil, safety: .system),
        "ControlCenter": .init(friendly: "Denetim Merkezi", summary: "Denetim Merkezi ve menü çubuğu öğeleri.", busyReason: nil, safety: .system),
        "NotificationCenter": .init(friendly: "Bildirim Merkezi", summary: "Bildirimleri ve widget'ları gösterir.", busyReason: nil, safety: .system),
        "WallpaperAgent": .init(friendly: "Duvar kâğıdı", summary: "Masaüstü arka planını (dinamik duvar kâğıtları dahil) çizer.", busyReason: "Hareketli/dinamik duvar kâğıtları GPU kullanır.", safety: .system),
        "com.apple.WebKit.WebContent": .init(friendly: "Safari / WebKit sekmesi", summary: "Bir web sayfasının içeriğini çalıştırır.", busyReason: "Ağır bir web sitesi (video, reklam, web uygulaması) çalışıyor.", safety: .safeToQuit),
        "com.apple.WebKit.Networking": .init(friendly: "WebKit ağ işlemi", summary: "Safari ve WebKit tabanlı uygulamaların ağ trafiği.", busyReason: "İndirme veya yoğun sayfa yükleme.", safety: .system),
        "com.apple.WebKit.GPU": .init(friendly: "WebKit grafik işlemi", summary: "Web sayfalarının grafik/video işlemesi.", busyReason: "Video veya WebGL içerik oynatılıyor.", safety: .system),
        "avconferenced": .init(friendly: "FaceTime görüşme motoru", summary: "FaceTime ve sistem görüşmelerinin ses/görüntü iletimi.", busyReason: "Görüşme sırasında yoğun ağ kullanır.", safety: .system),
        "callservicesd": .init(friendly: "Arama servisi", summary: "Telefon ve FaceTime aramalarını yönetir.", busyReason: nil, safety: .system),
        "imagent": .init(friendly: "iMessage", summary: "Mesajlar ve iMessage bağlantısı.", busyReason: nil, safety: .system),
        "identityservicesd": .init(friendly: "Apple kimlik servisleri", summary: "iMessage/FaceTime kimlik ve anahtarları.", busyReason: nil, safety: .system),
        "parsecd": .init(friendly: "Siri/Spotlight önerileri", summary: "Spotlight ve Safari için çevrimiçi öneriler getirir.", busyReason: nil, safety: .system),
        "siriactionsd": .init(friendly: "Siri eylemleri", summary: "Kestirmeler ve Siri eylemleri.", busyReason: nil, safety: .system),
        "assistantd": .init(friendly: "Siri", summary: "Siri asistanı.", busyReason: nil, safety: .system),
        "biomed": .init(friendly: "Biome (kullanım verisi)", summary: "Uygulama kullanım verilerini kişiselleştirme için kaydeder.", busyReason: nil, safety: .system),
        "amsaccountsd": .init(friendly: "App Store hesabı", summary: "App Store hesap servisi.", busyReason: nil, safety: .system),
        "appstoreagent": .init(friendly: "App Store ajanı", summary: "App Store güncellemelerini indirir.", busyReason: "Uygulama güncellemeleri indiriliyor.", safety: .system),
        "commerce": .init(friendly: "App Store satın alma", summary: "App Store işlemleri.", busyReason: nil, safety: .system),
        "spindump": .init(friendly: "Donma analizi", summary: "Yanıt vermeyen uygulamalar için tanı raporu oluşturur.", busyReason: "Bir uygulama dondu ve rapor hazırlanıyor.", safety: .system),
        "ReportCrash": .init(friendly: "Çökme raporlayıcı", summary: "Çöken uygulamalar için rapor oluşturur.", busyReason: "Bir uygulama tekrar tekrar çöküyor olabilir.", safety: .system),
        "diagnosticd": .init(friendly: "Tanı servisi", summary: "Sistem tanı verilerini toplar.", busyReason: nil, safety: .system),
        "sysmond": .init(friendly: "Sistem izleme", summary: "Etkinlik Monitörü gibi araçlara süreç bilgisi sağlar.", busyReason: nil, safety: .system),
        "runningboardd": .init(friendly: "Süreç yaşam döngüsü", summary: "Uygulamaların arka plan önceliklerini yönetir.", busyReason: nil, safety: .critical),
        "thermalmonitord": .init(friendly: "Isı izleme", summary: "Sıcaklığı izler ve gerekirse performansı kısar.", busyReason: nil, safety: .critical),
        "corebrightnessd": .init(friendly: "Parlaklık", summary: "Ekran parlaklığı ve Night Shift.", busyReason: nil, safety: .system),
        "locationd": .init(friendly: "Konum servisleri", summary: "Konum bilgisini sağlar (Wi-Fi tabanlı).", busyReason: nil, safety: .system),
        "nehelper": .init(friendly: "Ağ uzantısı yardımcısı", summary: "VPN ve içerik filtresi yapılandırmaları.", busyReason: nil, safety: .system),
        "nesessionmanager": .init(friendly: "VPN oturum yöneticisi", summary: "VPN bağlantılarını yönetir.", busyReason: nil, safety: .system),
        "neagent": .init(friendly: "VPN ajanı", summary: "Ağ uzantısı (VPN) eklentilerini çalıştırır.", busyReason: nil, safety: .system),
        "tccd": .init(friendly: "Gizlilik izinleri (TCC)", summary: "Kamera, mikrofon, dosya erişimi gibi izinleri denetler.", busyReason: nil, safety: .critical),
        "opendirectoryd": .init(friendly: "Dizin servisleri", summary: "Kullanıcı hesapları ve kimlik doğrulama.", busyReason: nil, safety: .critical),
        "notifyd": .init(friendly: "Bildirim servisi", summary: "Sistem içi bildirimler.", busyReason: nil, safety: .critical),
        "usbd": .init(friendly: "USB servisi", summary: "USB aygıtlarını yönetir.", busyReason: nil, safety: .system),
        "diskarbitrationd": .init(friendly: "Disk bağlama", summary: "Diskleri bağlar/ayırır.", busyReason: nil, safety: .critical),
        "fseventsd": .init(friendly: "Dosya olayları", summary: "Dosya değişikliklerini kaydeder (Time Machine, Spotlight için).", busyReason: "Çok sayıda dosya değişikliği oluyor.", safety: .critical),
        "revisiond": .init(friendly: "Belge sürümleri", summary: "Belgelerin otomatik sürüm geçmişi.", busyReason: nil, safety: .system),
        "hidd": .init(friendly: "Giriş aygıtları", summary: "Klavye, fare ve trackpad girişleri.", busyReason: nil, safety: .critical),
        "audioclocksyncd": .init(friendly: "Ses saati", summary: "Ses aygıtı senkronizasyonu.", busyReason: nil, safety: .system),
        "softwareupdate_notify_agent": .init(friendly: "Güncelleme bildirimi", summary: "Güncelleme bildirimlerini gösterir.", busyReason: nil, safety: .system),
        "amfid": .init(friendly: "Kod imzası denetimi", summary: "Uygulamaların kod imzalarını çalışma anında doğrular.", busyReason: nil, safety: .critical),
        "endpointsecurityd": .init(friendly: "Endpoint Security", summary: "Güvenlik yazılımları için sistem olaylarını sağlar.", busyReason: nil, safety: .critical),
        "Spotlight": .init(friendly: "Spotlight arayüzü", summary: "Spotlight arama penceresi.", busyReason: nil, safety: .system),
        "photolibraryd": .init(friendly: "Fotoğraflar kitaplığı", summary: "Fotoğraflar kitaplığını yönetir ve iCloud Fotoğrafları eşitler.", busyReason: "iCloud Fotoğrafları eşitlemesi sırasında yoğun ağ kullanır.", safety: .system),
        "cloudphotod": .init(friendly: "iCloud Fotoğrafları", summary: "Fotoğrafları iCloud ile eşitler.", busyReason: "Fotoğraf yükleme/indirme sürüyor.", safety: .system),
        "AMPDeviceDiscoveryAgent": .init(friendly: "Cihaz keşfi", summary: "Bağlı iPhone/iPad'leri algılar.", busyReason: nil, safety: .system),
        "MobileDeviceUpdater": .init(friendly: "iOS cihaz güncelleyici", summary: "Bağlı iOS cihazları için yazılım indirir.", busyReason: nil, safety: .system),
        "Google Chrome Helper": .init(friendly: "Chrome yardımcısı", summary: "Chrome sekme, eklenti veya servis işlemi.", busyReason: "Açık sekmeler veya eklentiler kaynak tüketiyor.", safety: .safeToQuit),
        "GoogleUpdater": .init(friendly: "Google güncelleyici", summary: "Chrome ve Google uygulamalarını günceller.", busyReason: "Güncelleme indiriyor.", safety: .safeToQuit),
        "ksfetch": .init(friendly: "Google güncelleme indirici", summary: "Google Keystone güncelleme indiricisi.", busyReason: "Güncelleme indiriyor.", safety: .safeToQuit),
        "Microsoft AutoUpdate": .init(friendly: "Microsoft güncelleyici", summary: "Office ve Microsoft uygulamalarını günceller.", busyReason: nil, safety: .safeToQuit),
        "node": .init(friendly: "Node.js", summary: "JavaScript çalışma ortamı (geliştirme araçları, sunucular).", busyReason: "Bir geliştirme sunucusu veya derleme çalışıyor.", safety: .safeToQuit),
        "python3": .init(friendly: "Python", summary: "Python betiği.", busyReason: nil, safety: .safeToQuit),
        "Python": .init(friendly: "Python", summary: "Python betiği.", busyReason: nil, safety: .safeToQuit),
        "java": .init(friendly: "Java", summary: "Java uygulaması (Minecraft, geliştirme araçları...).", busyReason: nil, safety: .safeToQuit),
        "com.docker.backend": .init(friendly: "Docker", summary: "Docker Desktop arka ucu.", busyReason: "Konteynerler çalışıyor.", safety: .safeToQuit),
        "qemu-system-aarch64": .init(friendly: "Sanal makine (QEMU)", summary: "Sanal makine çalıştırır.", busyReason: nil, safety: .safeToQuit),
        "HSSHydraNetworkExtension": .init(friendly: "Hotspot Shield VPN tüneli", summary: "Hotspot Shield VPN'in şifreli tünel trafiğini taşır.", busyReason: "VPN üzerinden giden tüm trafik bu süreçten geçer.", safety: .safeToQuit),
        "CloudflareWARP": .init(friendly: "Cloudflare WARP", summary: "Cloudflare WARP VPN/DNS istemcisi.", busyReason: nil, safety: .safeToQuit),
        "com.apple.geod": .init(friendly: "Konum ve harita servisi", summary: "Haritalar, Hava Durumu ve konuma bağlı özellikler için Apple sunucularıyla konuşur.", busyReason: nil, safety: .system),
        "geod": .init(friendly: "Konum ve harita servisi", summary: "Haritalar, Hava Durumu ve konuma bağlı özellikler için Apple sunucularıyla konuşur.", busyReason: nil, safety: .system),
        "com.apple.Safari.SafeBrowsing.Service": .init(friendly: "Safari Güvenli Gezinme", summary: "Zararlı ve sahte sitelerin listesini güncel tutar.", busyReason: nil, safety: .system),
        "IMTransferAgent": .init(friendly: "Mesajlar dosya aktarımı", summary: "iMessage ile gönderilen ve alınan fotoğraf ve dosyaları aktarır.", busyReason: "Büyük bir fotoğraf/video gönderiliyor ya da alınıyor.", safety: .system),
        "wifip2pd": .init(friendly: "Wi‑Fi doğrudan bağlantı", summary: "AirDrop, AirPlay ve Sidecar için cihazlar arası doğrudan Wi‑Fi bağlantısını yönetir.", busyReason: nil, safety: .system),
        "AddressBookSourceSync": .init(friendly: "Kişiler eşitleme", summary: "Kişiler'i iCloud ve diğer hesaplarla eşitler.", busyReason: nil, safety: .system),
        "AMPLibraryAgent": .init(friendly: "Müzik ve TV kitaplığı", summary: "Müzik ve TV uygulamalarının kitaplığını yönetir ve eşitler.", busyReason: "Kitaplık eşitlemesi ya da kapak indirme sürüyor.", safety: .system),
        "netbiosd": .init(friendly: "NetBIOS ad servisi", summary: "Windows ağlarındaki dosya paylaşımı için bilgisayarın adını yayınlar.", busyReason: nil, safety: .system),
        "com.apple.DriverKit-AppleBCMWLAN": .init(friendly: "Wi‑Fi sürücüsü", summary: "Mac'in Wi‑Fi donanımını çalıştıran sistem sürücüsü.", busyReason: "Yoğun Wi‑Fi trafiği ya da ağ taraması sırasında artar.", safety: .critical),
        "usbaudiod": .init(friendly: "USB ses servisi", summary: "USB'ye bağlı mikrofon, kulaklık ve ses kartlarının sesini taşır.", busyReason: "Bir USB ses cihazı kullanılıyor.", safety: .system),
        "launchservicesd": .init(friendly: "Uygulama kayıt servisi", summary: "Hangi dosyanın hangi uygulamayla açılacağını ve kurulu uygulamaları takip eder.", busyReason: "Yeni uygulama kurulduğunda ya da çok dosya açıldığında kısa süre çalışır.", safety: .critical),
        "claude": .init(friendly: "Claude Code", summary: "Anthropic'in komut satırında çalışan yapay zeka kodlama aracı.", busyReason: "Bir kodlama görevi üzerinde çalışıyor.", safety: .safeToQuit),
    ]

    static func lookup(_ execName: String) -> ProcessKnowledge? {
        if let k = table[execName] { return k }
        // Chromium/Electron helpers: "X Helper (Renderer)" etc.
        if execName.contains(" Helper") {
            let base = execName.components(separatedBy: " Helper").first ?? execName
            return ProcessKnowledge(friendly: "\(base) yardımcı işlemi", summary: "\(base) uygulamasının alt işlemi (sekme, grafik veya ağ servisi).",
                                    busyReason: "\(base) içinde açık pencere/sekme veya eklenti kaynak kullanıyor.", safety: .safeToQuit)
        }
        if execName.hasPrefix("com.apple.") {
            return ProcessKnowledge(friendly: execName, summary: "Apple sistem servisi (XPC).", busyReason: nil, safety: .system)
        }
        return nil
    }

    static func friendlyName(_ execName: String) -> String? {
        if let f = table[execName]?.friendly { return f }
        if execName.hasPrefix("com.apple.DriverKit-") { return "Sürücü: " + execName.dropFirst("com.apple.DriverKit-".count) }
        return nil
    }

    /// Processes that must never be terminated from Watchtower.
    static let protectedNames: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "logd", "opendirectoryd", "configd", "notifyd",
        "securityd", "secd", "tccd", "amfid", "diskarbitrationd", "fseventsd", "powerd", "runningboardd", "hidd", "coreaudiod",
        "mDNSResponder", "thermalmonitord", "Watchtower", "io.watchtower.helper", "io.watchtower.dpi",
    ]
}
