<div align="center">

<img src="Resources/AppIcon-1024.png" width="128" alt="Watchtower simgesi">

# Watchtower

### Mac'iniz için bir gözlem kulesi.

İnternet, performans, depolama, cihazlar ve güvenlik: hepsi **tek pencerede**, sade bir dille.<br>
Neyin neden olduğunu gösterir, tek tıkla yönetmenizi sağlar.

[![Son sürüm](https://img.shields.io/github/v/release/8ur4k/watchtower?label=s%C3%BCr%C3%BCm&color=2ec4b6&style=for-the-badge)](https://github.com/8ur4k/watchtower/releases/latest)
[![İndir](https://img.shields.io/badge/%E2%AC%87%EF%B8%8E%20%C4%B0ndir-macOS%2026%2B-111?style=for-the-badge&logo=apple)](https://github.com/8ur4k/watchtower/releases/latest)
[![Lisans](https://img.shields.io/badge/lisans-MIT-555?style=for-the-badge)](LICENSE)

<br>

<img src="docs/media/hero.gif" width="100%" alt="Watchtower tanıtımı: açılış animasyonu ve özellik turu">

<sub>▶ Videoyu yüksek kalitede izleyin: <a href="docs/media/watchtower-tour.mp4">watchtower-tour.mp4</a></sub>

</div>

---

## Bir bakışta

| | | |
|:---:|:---:|:---:|
| 🌐 **Ağ**<br><sub>Hangi uygulama, nereye, ne kadar. VPN arkasında bile.</sub> | ⚡ **Performans**<br><sub>İşlemci, bellek, ekran kartı, enerji.</sub> | 💽 **Depolama**<br><sub>Halka harita, akıllı temizlik, kopyalar.</sub> |
| 📡 **Cihazlar**<br><sub>Bluetooth radarı, AirTag uyarısı, USB, kamera.</sub> | 🎚️ **Ses Mikseri**<br><sub>Her uygulamaya ayrı ses, %300'e kadar.</sub> | 🛡️ **Güvenlik**<br><sub>Puan, açılış öğeleri, uzantılar, izinler.</sub> |
| 🕵️ **Kurulum Dedektifi**<br><sub>Bir kurulum Mac'e ne bıraktı?</sub> | 🌍 **DPI Bypass**<br><sub>VPN'siz, engelsiz internet.</sub> | 🔴 **Replay Buffer**<br><sub>Ekranın son dakikaları hep hazır.</sub> |
| 🚦 **Kurallar**<br><sub>Uygulamanın internetini kes, yavaşlat.</sub> | 🤖 **Asistan**<br><sub>Mac'inizle Türkçe konuşun.</sub> | 🔌 **Claude (MCP)**<br><sub>Claude, Watchtower'ı araç olarak kullanır.</sub> |

> **Verileriniz Mac'inizde kalır.** Watchtower hiçbir sunucuya veri göndermez. İsteğe bağlı yapay zeka açıksa
> yalnızca **adlar ve sayılar** paylaşılır; dosya içerikleri asla. Yapay zeka hiçbir şeyi kendi başına yapamaz:
> her işlem için Watchtower'ın içinde **sizin onayınız** istenir.

---

## Genel Bakış: Mac'inizin sağlığı tek ekranda

<img src="docs/media/overview-live.gif" width="100%" alt="Canlı genel bakış ekranı">

Sağlık puanı, canlı göstergeler ve **"şu an dikkat etmeniz gerekenler"**. Watchtower bir sorun fark ettiğinde
(bir uygulama işlemciyi yoruyor, disk doluyor, mikrofon açık) onu size kendisi söyler.

---

## 🌐 Ağ: interneti kim yiyor?

<table>
<tr>
<td width="50%"><img src="docs/media/network.png" alt="Ağ ekranı"></td>
<td width="50%"><img src="docs/media/network-app.png" alt="Uygulama trafik ayrıntısı"></td>
</tr>
<tr>
<td><b>Hangi uygulama ne kadar indiriyor, hangi sitelere bağlanıyor:</b> canlı, saniye saniye. VPN açıkken bile gerçek hedefler görünür.</td>
<td><b>Trafiğin nedeni:</b> Discord'un trafiği sesli sohbet, güncelleme ve medya diye ayrılır. Uygulamanın internetini <b>tek tıkla kesin</b> ya da <b>hızını sınırlayın</b>.</td>
</tr>
</table>

<img src="docs/media/packets.gif" width="100%" alt="Canlı paket izleyici">

**Canlı paket izleyici.** Bir uygulamanın paketlerini canlı görün: DNS, TLS (SNI), QUIC ve düz HTTP okunur hale getirilir.
30 saniyelik `.pcap` kaydı alıp Wireshark'ta açabilirsiniz. Şifreli içerik şifreli kalır; Watchtower bunun aksini iddia etmez.

---

## ⚡ Performans

<img src="docs/media/performance.png" width="100%" alt="Performans ekranı">

İşlemci, bellek, **ekran kartı** ve enerji kullanımı uygulama uygulama. Buradan uygulamaları kapatabilir, duraklatabilir,
önceliklerini değiştirebilir ya da verimli çekirdeklere alabilirsiniz. Kritik sistem süreçleri hiçbir zaman durdurulmaz.

---

## 💽 Depolama: diskinizi haritalayın

<table>
<tr>
<td width="50%"><img src="docs/media/storage-scan.gif" alt="Disk tarama ve halka harita"></td>
<td width="50%"><img src="docs/media/cleanup.png" alt="Akıllı temizlik"></td>
</tr>
<tr>
<td><b>Halka harita.</b> Tüm disk saniyeler içinde taranır. Halkaya tıklayın, klasörün içine girin. Her dosyanın önizlemesi, tarihleri, nereden indirildiği ve hangi uygulamanın oluşturduğu görünür.</td>
<td><b>Akıllı Temizlik.</b> Önbellekler, kaldırılmış uygulamaların kalıntıları, eski günlükler: neyin <b>güvenle</b> silinebileceği renklerle gösterilir. Silinenler önce <b>Çöp Sepeti'ne</b> gider.</td>
</tr>
</table>

Ayrıca: büyük dosyalar, kopya dosyalar, kalıntılarıyla birlikte uygulama kaldırma ve canlı disk etkinliği
(hangi uygulama şu an diske ne yazıyor).

<img src="docs/media/storage.png" width="100%" alt="Depolama haritası">

---

## 📡 Cihazlar: etrafınızda neler var?

<img src="docs/media/radar.gif" width="100%" alt="Bluetooth radarı">

**Bluetooth radarı**, yakındaki telefonları, kulaklıkları, saatleri ve **takip cihazlarını (AirTag vb.)** mesafesiyle gösterir.
Ayrıca Bluetooth cihazlarının pil düzeyleri, USB ve diskler, ses aygıtları, kamerayı ve mikrofonu şu an kimin kullandığı, ekranlar.

---

## 🎚️ Ses Mikseri: her uygulamaya ayrı ses

<img src="docs/media/mixer.png" width="100%" alt="Ses Mikseri">

Her uygulamanın sesini ayrı **kısın, susturun, %300'e kadar yükseltin** ya da başka bir çıkışa (kulaklık / hoparlör) gönderin.
Menü çubuğunda Denetim Merkezi görünümlü bir panel de var. **Mikrofon önceliği:** mikrofonlarınızı sıraya koyun; biri takılınca
ya da çıkarılınca Mac doğru mikrofona kendiliğinden geçer.

---

## 🛡️ Güvenlik

<table>
<tr>
<td width="50%"><img src="docs/media/security.png" alt="Güvenlik durumu"></td>
<td width="50%"><img src="docs/media/startup.png" alt="Başlangıç öğeleri"></td>
</tr>
<tr>
<td><b>Güvenlik puanı</b> ve macOS korumalarının durumu: SIP, Gatekeeper, FileVault, güvenlik duvarı, XProtect…</td>
<td><b>Açılışta çalışan her şey</b> risk notuyla. İmzasız, onaysız ya da programı silinmiş öğeler işaretlenir; tek tıkla, <b>geri alınabilir</b> şekilde kapatılır.</td>
</tr>
</table>

Tarayıcı ve sistem uzantıları, gizlilik izinleri (kamera, mikrofon, ekran kaydı…), açık portlar, VPN sızıntısı ve şüpheli süreçler.

---

## 🕵️ Kurulum Dedektifi: bir kurulum Mac'inize ne bıraktı?

<img src="docs/media/installs.png" width="100%" alt="Kurulum Dedektifi raporu">

Bir `.dmg` açtığınızda ya da `.pkg` kurduğunuzda Watchtower kendiliğinden kayda başlar. Kurulum bitince elinizde bir rapor olur:
**ne eklendi, ne değişti, ne silindi**, hangisi dikkat gerektiriyor (yönetici yetkili yardımcılar, arka plan servisleri,
sistem uzantıları). **Kalıntısız Kaldır** ile hepsi geri alınır; kurulumdan önce var olan hiçbir şeye dokunulmaz.

---

## 🌍 DPI Bypass: VPN olmadan engelsiz internet

<img src="docs/media/dpi.png" width="100%" alt="DPI Bypass">

Bazı internet sağlayıcıları siteleri, bağlantının ilk paketine (TLS ClientHello) bakarak engeller. DPI Bypass bu paketi
sağlayıcının okuyamayacağı şekilde parçalar ve sahte paketlerle şaşırtır; trafiğiniz **hiçbir sunucuya gitmez**, VPN değildir,
hızınız düşmez. Güvenli DNS (DoH) içerir. Uygulamadan bağımsız bir servis olarak çalışır, Mac açılır açılmaz devrededir.
Sorun çıkarsa kendini güvenli moda alır.

---

## 🔴 Replay Buffer: o anı kaçırmayın

<table>
<tr>
<td width="50%"><img src="docs/media/replay.png" alt="Replay Buffer ayarları"></td>
<td width="50%"><img src="docs/media/replay-censor.png" alt="Uygulama sansürü"></td>
</tr>
<tr>
<td>Ekranın (ve sesin) <b>son dakikaları</b> hep hazırda tutulur. Bir şey olduğunda <b>⌘0</b>'a basın: o an kaydedilmiş olur. Oyun konsollarındaki "son 15 dakikayı kaydet" gibi, Mac'te.</td>
<td><b>Gizlilik:</b> seçtiğiniz uygulamalar kayıtta <b>bulanık, pikselli ya da siyah</b> görünür veya hiç görünmez; sesleri de kayda girmez. Yerleşik düzenleyiciyle kesin, sesleri ayırın, efekt ekleyin.</td>
</tr>
</table>

---

## 🤖 Asistan ve Claude bağlantısı

<img src="docs/media/assistant.png" width="100%" alt="Asistan">

"İnternetimi yavaşlatan ne?", "Diskte güvenle silebileceğim en büyük şeyler neler?" diye **Türkçe sorun**. Asistan
Watchtower'ın verilerine bakıp cevaplar; bir işlem yapması gerekirse (uygulama kapatma, engelleme, silme) önce **onay kartı** gösterir.

Watchtower bir **MCP sunucusu** da içerir: Claude (masaüstü ya da Claude Code) Watchtower'ı araç olarak kullanabilir.
Claude'un her eylemi yine Watchtower'ın içinde sizin onayınızı bekler.

---

## ⬇️ Kurulum

1. **[Son sürümü indirin](https://github.com/8ur4k/watchtower/releases/latest)** (`Watchtower-….zip`).
2. Zip'i açın, **Watchtower.app**'i **Uygulamalar** klasörüne sürükleyin.
3. İlk açılışta macOS *"geliştirici doğrulanamadı"* diyebilir: Watchtower Apple'a ücretli olarak noter onaylatılmadı.
   **Sistem Ayarları › Gizlilik ve Güvenlik** bölümünün altındaki **"Yine de Aç"** düğmesine basın. Ya da Terminal'de:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Watchtower.app
   ```

4. Karşılama ekranı gereken izinleri tek tek, ne işe yaradıklarıyla birlikte gösterir. Hepsi isteğe bağlıdır.

**Gereksinim:** macOS 26 (Tahoe) veya üzeri, Apple Silicon.

<details>
<summary><b>Hangi izin ne işe yarar?</b></summary>

| İzin | Ne işe yarar |
|---|---|
| **Tam Disk Erişimi** | Diskin tamamını haritalamak, gizlilik izinlerini ve güvenlik ayarlarını okumak |
| **Yardımcı servis (yönetici)** | İnternet engelleme ve hız sınırı, VPN arkasındaki trafiği çözme, canlı disk etkinliği, sistem süreçlerini yönetme. Kurulurken Mac parolanızı bir kez sorar. |
| **Bildirimler** | Disk dolunca, yeni bir uygulama internete çıkınca ya da şüpheli bir şey olunca haber vermek |
| **Konum** | Yalnızca bağlı olduğunuz Wi‑Fi ağının adını görmek için (macOS bu adı başka türlü vermez). Konumunuz kullanılmaz. |
| **Bluetooth** | Yakındaki cihaz radarı ve takip cihazı uyarısı |
| **Sistem sesi kaydı** | Ses Mikseri (uygulama seslerini ayrı ayarlamak için) |
| **Ekran kaydı** | Yalnızca Replay Buffer açıksa |

Bu ekrana daha sonra **Yardım › İzinler ve Kurulum…** menüsünden dönebilirsiniz.
</details>

---

## 🔒 İlkeler

- **Yerel.** Hesap yok, sunucu yok, takip yok.
- **Önce Çöp Sepeti.** Silme işlemleri varsayılan olarak Çöp Sepeti'ne taşır; kalıcı silme ayrıca onay ister.
  `/System`, `/usr`, ev klasörünüzün kendisi gibi kritik yerler hiçbir yolla silinemez.
- **Yapay zeka yalnızca bakar.** Ona yalnızca adlar, boyutlar ve tarihler gider; dosya içerikleri ve paket içerikleri asla.
  Her eylem sizin onayınızla olur. Anahtar girilmezse hiçbir yapay zeka düğmesi görünmez.
- **Geri alınabilir.** Kapatılan açılış öğeleri, kurallar, engeller: hepsi tek tıkla geri alınır.

---

## 🛠️ Teknik ayrıntılar

Watchtower, Command Line Tools ile derlenen yerel bir **SwiftUI** uygulamasıdır (~45.000 satır Swift, harici bağımlılık yok).
Yetki gerektiren işler, her biri ayrı ve sınırlı birer servise ayrılmıştır:

```mermaid
flowchart LR
    subgraph User["Kullanıcı oturumu"]
        APP["Watchtower.app<br/>SwiftUI · @Observable"]
        REPLAY["Watchtower Replay<br/>launchd ajanı · ScreenCaptureKit"]
        MCP["watchtower-mcp<br/>stdio ⇄ unix soket köprüsü"]
        CLAUDE["Claude / MCP istemcisi"]
    end
    subgraph Root["root (launchd daemon)"]
        HELPER["io.watchtower.helper<br/>pf · dummynet · pktap · fs_usage"]
        DPI["io.watchtower.dpi<br/>relay · desync · DoH"]
    end
    CLAUDE --> MCP -- "agent.sock (onay kartı)" --> APP
    APP -- "helper.sock<br/>imza doğrulamalı" --> HELPER
    APP -- "control.sock" --> DPI
    APP -- "control.sock" --> REPLAY
    HELPER -. "pf anchor 250" .-> NET(("Ağ"))
    DPI -. "pf anchor 251 · route-to lo0" .-> NET
```

<details>
<summary><b>Bileşenler</b></summary>

| Bileşen | Ne yapar |
|---|---|
| `Sources/Watchtower` | Uygulama. `nettop` ile uygulama başına trafik, `libproc`/IOKit ile süreç, GPU ve enerji ölçümü, `getattrlistbulk` ile disk tarayıcı (struct-of-arrays dosya ağacı), CoreBluetooth radarı, Core Audio process tap ile ses mikseri, SQLite kullanım geçmişi, DeepSeek asistanı. |
| `Sources/WatchtowerHelper` | root yardımcı servis. Uygulama başına engel/sınır: her soketin yerel portuna **pf** kuralı (anchor `com.apple/250.Watchtower`) ve **dummynet** boruları; `/etc/hosts` işaretli bölümü; **pktap** üzerinden elle yazılmış çekirdek BPF süzgeciyle paket yakalama (DNS/SNI/HTTP ile uygulamaya atama); odaklı `fs_usage`. |
| `Sources/WatchtowerDPI` | Bağımsız root DPI aşma servisi: kullanıcıların 80/443 trafiği pf `rdr` ile yerel relay'e; TCP/TLS kayıt bölme, sıra dışı gönderim, ağa göre TTL'i ölçülmüş sahte ClientHello (ham soket), otomatik yedek yöntem, DoH. Her etkinleştirmede `nobody` kullanıcısıyla yol denetimi; sorun olursa güvenli mod. |
| `Sources/WatchtowerReplay` | Kullanıcı ajanı. Üç ScreenCaptureKit akışı (görüntü, sansür katmanı, ses), 4 sn'lik mp4 parçalarından oluşan tampon, yeniden kodlamadan birleştirme, gerçek zamanlı gürültü azaltma (vDSP), ayrı süreçte çalışan video düzenleyici. |
| `Sources/WatchtowerMCP` | Claude gibi MCP istemcileri için stdio ⇄ unix soket köprüsü. |
| `Sources/WatchtowerKit` | Ortak kod: JSON değerleri, satır tabanlı soket protokolü, nettop ayrıştırıcı, yardımcı protokolü, imza denetimi. |

</details>

<details>
<summary><b>Güvenlik modeli</b></summary>

- Yardımcı servis yalnızca **aynı sertifikayla imzalı** Watchtower'dan (`io.watchtower.app`) komut kabul eder.
- Yardımcı servis **hiçbir zaman** rastgele root kod çalıştırmaz, rastgele yere yazmaz/silmez: silme yalnızca bilinen kalıntı
  konumlarında ve sembolik bağlantıya karşı güvenli denetimle yapılır; kritik sistem süreçlerine sinyal gönderilmez.
- Yardımcı servis güncellemesi her zaman Mac parolası ister (parolasız kendini güncelleme bilerek kaldırıldı). Kurulum betiği
  kopyalanan ikiliyi root olarak `codesign -R` ile yeniden doğrular.
- Yapay zeka eylemleri (DeepSeek ya da MCP) her zaman uygulama içi onay kartından geçer.

</details>

<details>
<summary><b>Kaynaktan derleme</b></summary>

Xcode gerekmez; Command Line Tools yeter.

```bash
git clone https://github.com/8ur4k/watchtower.git && cd watchtower
scripts/setup-signing.sh      # bir kez: yerel imza sertifikası oluşturur
scripts/install.sh            # derler, imzalar, /Applications'a kurar ve açar
```

- Derleme: `swift build --build-system native` (varsayılan derleme sistemi bu kurulumda çalışmaz).
- `scripts/build.sh [release|debug]` → `dist/Watchtower.app` (uygulama, yardımcı servis, DPI servisi, Replay, MCP köprüsü).
- `scripts/release.sh "not"` → sürüm numarasını artırır, derler, zip'ler, uygulama içi güncelleme akışını yazar ve
  GitHub'da bir **Release** yayınlar.
- Kendi kendine testler (root gerekmez): `WatchtowerHelper --selftest`, `WatchtowerDPI --selftest`,
  `WatchtowerReplay --selftest`, `Watchtower --packet-selftest`.
- Ayrıntılı mimari notlar: [`CLAUDE.md`](CLAUDE.md).

</details>

<details>
<summary><b>Claude'a bağlama (MCP)</b></summary>

**Ayarlar › Yapay Zeka ve MCP** bölümündeki **MCP bağlantısına izin ver** varsayılan olarak açıktır. Claude Code için:

```bash
claude mcp add --scope user watchtower -- "/Applications/Watchtower.app/Contents/Helpers/watchtower-mcp"
```

Claude masaüstü uygulaması için Ayarlar'daki **Claude Masaüstüne Ekle…** düğmesini kullanın.
Okuma araçları (sistem özeti, bağlantılar, depolama, güvenlik…) onay gerektirmez; eylem araçları (kapatma, engelleme,
Çöp Sepeti'ne taşıma…) her seferinde Watchtower içinde onay ister.

**DeepSeek asistanı:** API anahtarınızı `~/Library/Application Support/Watchtower/deepseek-api-key.txt` dosyasına yapıştırın
(Ayarlar › Yapay Zeka ve MCP › **Dosyayı Aç**). Anahtar yoksa hiçbir yapay zeka düğmesi gösterilmez.

</details>

<details>
<summary><b>Dosyalar nerede?</b></summary>

| Yer | İçerik |
|---|---|
| `~/Library/Application Support/Watchtower/` | Ayarlar, kurallar, kullanım geçmişi, yapay zeka anahtarı, MCP soketi |
| `~/Downloads/Watchtower Kayıtları/` | Paket kayıtları (.pcap, Wireshark ile açılır) |
| `~/Movies/Watchtower Replay/` | Replay Buffer kayıtları |
| `/Library/PrivilegedHelperTools/` | Yardımcı servis ve DPI servisi |
| `/Library/Logs/Watchtower/` | Servis günlükleri |
| `/etc/hosts` (işaretli bölüm) | Engellenen alan adları |

Yardımcı servisi **Ayarlar › Yardımcı Servis › Kaldır…** ile kaldırınca tüm güvenlik duvarı kuralları ve alan adı engelleri de temizlenir.

</details>

---

<details>
<summary>🇬🇧 <b>In English</b></summary>

**Watchtower** is a native macOS 26+ "control tower" for your Mac (UI in Turkish): per-app network usage that sees through
VPNs, one-click per-app blocking and speed limits (pf + dummynet), a live packet inspector (DNS/TLS/QUIC, pcap export),
CPU/GPU/memory/energy per app, a sunburst disk map with smart cleanup, a Bluetooth radar with tracker alerts, a per-app
volume mixer (Core Audio process taps), a security score with startup-item auditing, an install detective that records what
an installer added and can cleanly undo it, a VPN-free DPI bypass daemon, and a replay buffer that keeps the last minutes of
your screen with per-app censoring. An optional AI assistant (DeepSeek) and an MCP server let Claude use Watchtower as a tool;
every action requires your approval inside the app, and only metadata (names, sizes, dates) is ever shared.
Everything runs locally. MIT licensed.

</details>

<div align="center">
<br>
<sub>Watchtower · Mac'iniz için bir gözlem kulesi · <a href="LICENSE">MIT</a></sub>
</div>
