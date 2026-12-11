# Watchtower

Mac'iniz için bir **gözlem kulesi**. İnterneti, işlemciyi, belleği, diski, cihazları ve güvenliği tek yerden izler.
Neyin neden olduğunu sade bir dille anlatır ve hepsini yönetmenizi sağlar.

macOS 26 ve üzeri için yazılmış, tamamen yerel çalışan bir uygulamadır. Verileriniz hiçbir sunucuya gönderilmez.
İsteğe bağlı yapay zeka özelliği açıksa yalnızca dosya ve uygulama **adları** paylaşılır, içerikler asla gönderilmez.

---

## Kurulum

Terminalde proje klasöründe şunu çalıştırın:

```bash
scripts/install.sh
```

Bu komut uygulamayı derler, imzalar, `/Applications/Watchtower.app` olarak kurar ve açar.

İlk açılışta bir karşılama ekranı çıkar ve gereken izinleri tek tek gösterir:

| İzin | Ne işe yarar |
|---|---|
| **Tam Disk Erişimi** | Diskin tamamını haritalamak, gizlilik izinlerini ve güvenlik ayarlarını okumak |
| **Yardımcı servis (yönetici)** | İnternet engelleme ve hız sınırı, VPN arkasındaki trafiği çözme, canlı disk etkinliği, sistem süreçlerini yönetme. Kurulurken macOS parolanızı sorar. |
| **Bildirimler** | Disk dolunca, yeni bir uygulama internete çıkınca ya da şüpheli bir şey olunca haber vermek |
| **Konum** | Yalnızca bağlı olduğunuz Wi‑Fi ağının adını görmek için. macOS bu adı başka türlü vermez. Konumunuz kullanılmaz. |
| **Bluetooth** | Yakındaki cihaz radarı ve takip cihazı (AirTag vb.) uyarısı |

Bu ekrana daha sonra **Yardım › İzinler ve Kurulum…** menüsünden dönebilirsiniz.

## Neler yapabilir?

- **Genel Bakış:** Sağlık puanı, canlı göstergeler ve "şu an dikkat etmeniz gerekenler".
- **Ağ:**
  - Hangi uygulamanın ne kadar indirip yüklediğini ve hangi sitelere bağlandığını gösterir.
  - Trafiği uygulamanın içinde de ayırır. Örneğin Discord için sesli sohbet, güncellemeler ve medya ayrı görünür.
  - VPN açıkken bile gerçek hedefler görünür.
  - Bir uygulamanın interneti tek tıkla kesilebilir ya da hızı sınırlanabilir.
  - Alan adı engelleme, canlı bağlantılar, geçmiş grafikler ve ağ tanılaması da burada.
  - Bir uygulamanın paketlerini canlı izleyebilir, 30 saniyelik Wireshark kaydı alabilirsiniz.
- **Performans:** İşlemci, bellek, ekran kartı ve enerji kullanımı uygulama ve süreç bazında. Buradan uygulamaları kapatabilir, duraklatabilir, önceliklerini değiştirebilir ya da verimli çekirdeklere alabilirsiniz.
- **Depolama:**
  - Halka harita ile klasörlerin içine girip çıkabilirsiniz.
  - Her dosya için önizleme, boyut, oluşturma/açılma/değiştirilme tarihleri ve nereden indirildiği görünür. Hangi uygulamanın oluşturduğu tahmin edilir.
  - Akıllı temizlik bölümü artıkları, önbellekleri ve uzun süredir dokunulmamış dosyaları renklerle ayırır.
  - Büyük dosyalar, kopya dosyalar, uygulama kaldırma (artıklarıyla birlikte) ve canlı disk etkinliği de burada.
- **Cihazlar:** Bluetooth cihazları ve pil düzeyleri, yakındaki cihaz radarı, USB, ses aygıtları, kamera ve mikrofonu kullananlar, ekranlar.
- **Güvenlik:** Güvenlik puanı, açılışta çalışan öğeler (risk puanıyla; geri alınabilir şekilde kapatılır), tarayıcı ve sistem uzantıları, gizlilik izinleri, açık portlar, VPN sızıntısı ve şüpheli süreçler.
- **Kurallar:** İnternet engelleme ve hız sınırı kuralları, engellenen alan adları, uyarı kuralları. Kurallar uygulama kapalıyken de geçerli kalır.
- **Etkinlik:** Yapılan her şeyin tarihçesi; kimin yaptığı da yazar (siz, yapay zeka, Watchtower).

Silme işlemleri varsayılan olarak **Çöp Sepeti'ne taşır**. Kalıcı silme için ayrıca onay istenir. Sistem için kritik
konumlar (örneğin `/System`, `/usr`, ev klasörünün kendisi) hiçbir yolla silinemez.

## Yapay zeka (DeepSeek), isteğe bağlı

Anahtar dosyası şurada:

```
~/Library/Application Support/Watchtower/deepseek-api-key.txt
```

Dosyayı açıp DeepSeek API anahtarınızı yapıştırın ve kaydedin. Yapay zeka özellikleri kendiliğinden görünür.
Dosyayı bulmak için **Ayarlar › Yapay Zeka ve MCP** bölümündeki **Dosyayı Aç** / **Finder'da Göster** düğmelerini veya
**Yardım › Watchtower Veri Klasörünü Göster** menüsünü kullanabilirsiniz.

- Anahtar yoksa hiçbir yapay zeka düğmesi gösterilmez.
- Yapay zekaya yalnızca adlar, klasör yapısı, boyutlar ve tarihler gider. Dosya içerikleri **asla** gönderilmez.
- Yapay zeka kendi başına hiçbir şey yapamaz. Her eylem için Watchtower'ın içinde bir onay kartı çıkar. Onaylarsanız işlem yapılır, reddederseniz yapılmaz.
- Depolamada "Puanlat" düğmesi dosyaları silinebilirlik açısından puanlar ve neden önemli olduklarını kısaca yazar. Analize kendi notunuzu da ekleyebilirsiniz, örneğin "Discord ile ilgili olanları bul".

## Claude ile bağlantı (MCP)

Watchtower bir MCP sunucusu içerir; Claude Watchtower'ı kullanarak sorunları bulabilir.
Örneğin "internetimi yavaşlatan şeyi Watchtower ile bul" diyebilirsiniz.
Claude bir işlem yapmak istediğinde onay sorusu sohbette değil, **Watchtower'ın içinde** çıkar.
Düğmelerle ya da yazarak yanıt verebilirsiniz. Yapay zeka çalışırken Watchtower ekranın kenarında bir çerçeve gösterir.

1. **Ayarlar › Yapay Zeka ve MCP** bölümündeki **MCP bağlantısına izin ver** seçeneği varsayılan olarak açıktır. Kapatırsanız hiçbir yapay zeka Watchtower'a bağlanamaz. Bağlantıyı yalnızca Watchtower'ın kendi imzalı köprüsü kurabilir.
2. Claude Code için şu komutu çalıştırın (komut Ayarlar'da da kopyalanmaya hazır duruyor):

```bash
claude mcp add --scope user watchtower -- "/Applications/Watchtower.app/Contents/Helpers/watchtower-mcp"
```

Claude masaüstü uygulaması için Ayarlar'daki **Claude Masaüstüne Ekle…** düğmesini kullanın.
Bu proje klasöründeki `.mcp.json` dosyası, Claude Code bu klasörde açıldığında bağlantıyı kendiliğinden önerir.

Claude'un kullanabildiği araçlar:
- **Okuma araçları** (sistem özeti, uygulamalar, bağlantılar, alan adları, depolama, güvenlik, cihazlar…) onay gerektirmez.
- **Eylem araçları** (uygulama kapatma, internet engelleme/sınırlama, Çöp Sepeti'ne taşıma, başlangıç öğesi kapatma…) her seferinde Watchtower içinde onay ister.

## Güncellemeler

Yeni bir sürüm hazırlanınca şu komut çalıştırılır:

```bash
scripts/release.sh "Türkçe değişiklik notu"
```

Açık olan Watchtower birkaç saniye içinde **"Güncelle ve Yeniden Başlat"** bandını gösterir. Tıklayınca:

1. Yeni sürüm indirilir.
2. Bütünlüğü (SHA‑256) ve imzası doğrulanır.
3. Uygulama yeni sürüme geçip yeniden açılır.

Uygulama güncellemeleri parola istemez. Yardımcı servisin kendisi değiştiğinde (bu seyrek olur) **Ayarlar › Yardımcı Servis** bölümünde **Yeniden Kur / Güncelle** düğmesi çıkar. Güvenlik gereği bu adımda parolanız sorulur.

## Klasörler

| Yer | İçerik |
|---|---|
| `~/Library/Application Support/Watchtower/` | Ayarlar, kurallar, kullanım geçmişi, yapay zeka anahtarı, MCP soketi |
| `~/Downloads/Watchtower Kayıtları/` | Paket kayıtları (.pcap, Wireshark ile açılır) |
| `/Library/PrivilegedHelperTools/io.watchtower.helper` | Yardımcı servis (yönetici yetkili) |
| `/Library/Logs/Watchtower/helper.log` | Yardımcı servis günlüğü |
| `/etc/hosts` (işaretli bölüm) | Engellenen alan adları |

Yardımcı servisi kaldırmak için **Ayarlar › Yardımcı Servis › Kaldır…** yeterlidir. Kaldırınca tüm güvenlik duvarı
kuralları ve alan adı engelleri de temizlenir.

## Geliştirici notları

- Yalnızca Command Line Tools ile derlenir: `swift build --build-system native`.
- `scripts/build.sh [release|debug]` uygulamayı `dist/Watchtower.app` olarak paketler ve imzalar.
- `scripts/setup-signing.sh` yerel imza sertifikasını bir kez oluşturur. Kararlı sertifika sayesinde macOS izinleri güncellemelerde korunur ve yardımcı servis yalnızca bu sertifikayla imzalı Watchtower'ı kabul eder.
- `.build/…/WatchtowerHelper --selftest` paket çözümleyicilerini, çekirdek süzgecini ve güvenlik duvarı kural sözdizimini yönetici yetkisi olmadan sınar.
- Ayrıntılar için `CLAUDE.md`'ye bakın.
