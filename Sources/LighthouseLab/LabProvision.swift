import Foundation
import LighthouseKit

/// The script that gives the clean lab Mac a lived-in life, run once inside the lab Mac during the setup. Everything is
/// made up and small: a few photos (resized from macOS's own pictures), Turkish documents, downloads, screenshots,
/// Terminal history, real visits to everyday sites, an ordinary computer name, dates spread over the last two years.
/// It also keeps the Mac quiet and the same (no sleep, no automatic updates), logs in automatically and trusts the
/// lab's root certificate (HTTPS read in the middle). It reports each step to the lab's router (http://192.168.1.1)
/// and shuts the lab Mac down at the end. Photos and documents are written from the outside (`life`).
enum LabProvision {
    static func script(account: String, fullName: String, password: String) -> String {
        let first = fullName.split(separator: " ").first.map(String.init) ?? account
        let ascii = first.folding(options: [.diacriticInsensitive], locale: Locale(identifier: "tr_TR")).replacingOccurrences(of: "ı", with: "i")
        return template
            .replacingOccurrences(of: "__PASSWORD__", with: password)
            .replacingOccurrences(of: "__ACCOUNT__", with: account)
            .replacingOccurrences(of: "__FIRST__", with: first)
            .replacingOccurrences(of: "__FIRSTASCII__", with: ascii)
            .replacingOccurrences(of: "__FULL__", with: fullName)
    }

    private static let template = #"""
#!/bin/bash
P='__PASSWORD__'; U='__ACCOUNT__'; G=http://192.168.1.1
S() { printf '%s\n' "$P" | sudo -S -p '' "$@"; }
step() { curl -s -m 5 "$G/step/$1" >/dev/null 2>&1; }
H="/Users/$U"
step start

# The full name exactly (typed in Setup Assistant, maybe without capitals or Turkish letters).
S dscl . -create "/Users/$U" RealName "__FULL__"
# An ordinary computer name (Setup Assistant names a virtual one after the virtual machine).
S scutil --set ComputerName "__FIRST__’s MacBook Air"
S scutil --set LocalHostName "__FIRSTASCII__s-MacBook-Air"
S scutil --set HostName "__FIRSTASCII__s-MacBook-Air"
S systemsetup -settimezone Europe/Istanbul >/dev/null 2>&1
# Awake and the same on every run: no sleep, no automatic updates.
S pmset -a sleep 0 displaysleep 0 disksleep 0 powernap 0 >/dev/null 2>&1
S softwareupdate --schedule off >/dev/null 2>&1
S defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload -bool false
S defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false
S defaults write /Library/Preferences/com.apple.SoftwareUpdate ConfigDataInstall -bool false
S defaults write /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall -bool false
S defaults write /Library/Preferences/com.apple.commerce AutoUpdate -bool false
S sysadminctl -autologin set -userName "$U" -password "$P" >/dev/null 2>&1
defaults write com.apple.screensaver idleTime -int 0
step settings

# The lab's root certificate.
if curl -s -m 10 "$G/ca.pem" -o /tmp/lab-ca.pem && [ -s /tmp/lab-ca.pem ]; then
  S security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain /tmp/lab-ca.pem && step cert-ok || step cert-failed
  rm -f /tmp/lab-ca.pem
fi

# Terminal history: an everyday user who once followed a guide or two.
cat > "$H/.zsh_history" <<'HIST'
cd Downloads
ls
open .
cd ..
ping google.com
networkQuality
ls -la
clear
sw_vers
cd Desktop
ls
HIST
F="$H/.zsh_history"; age 120
step terminal

# Some browsing (real visits; the history and caches are real).
for u in https://www.google.com.tr https://www.youtube.com https://tr.wikipedia.org/wiki/İstanbul https://www.hurriyet.com.tr https://www.trendyol.com https://www.sahibinden.com https://www.mgm.gov.tr; do
  open -g -a Safari "$u"; sleep 6
done
sleep 4; pkill -x Safari
open -g -a TextEdit "$H/Documents/Tatil planı.rtf"; sleep 3; pkill -x TextEdit
open -g -a Preview "$H/Pictures/iPhone/$(ls "$H/Pictures/iPhone" | head -1)"; sleep 3; pkill -x Preview
step browsing

# Every analysis starts clean: nothing reopens its windows at login (Safari's tabs from here would look like the
# analysed program's traffic).
defaults write -g NSQuitAlwaysKeepsWindows -bool false
defaults write com.apple.loginwindow TALLogoutSavesState -bool false
find "$H/Library/Daemon Containers" -maxdepth 6 -name "*.savedState" -path "*Saved Application State*" -exec rm -rf {} + 2>/dev/null
rm -rf "$H/Library/Saved Application State"/*.savedState 2>/dev/null
rm -f "$H/Library/LaunchAgents/io.lab.firstrun.plist" "$H/.lab-firstrun.sh"
step done
sleep 2
S shutdown -h now
"""#

    /// The detailed mode's one-time login script: installs the recorder as a root service (Apple's own eslogger when the
    /// lab Mac allows it, else fs_usage) that sends what it sees to the lab's router, then shuts the lab Mac down.
    static func agentInstall(account: String, password: String) -> String {
        agentTemplate.replacingOccurrences(of: "__PASSWORD__", with: password).replacingOccurrences(of: "__ACCOUNT__", with: account)
            .replacingOccurrences(of: "__PORT__", with: String(Lab.agentPort))
    }

    private static let agentTemplate = #"""
#!/bin/bash
P='__PASSWORD__'; U='__ACCOUNT__'; G=http://192.168.1.1
S() { printf '%s\n' "$P" | sudo -S -p '' "$@"; }
step() { curl -s -m 5 "$G/step/$1" >/dev/null 2>&1; }
step start
cat > /tmp/wt-rec.sh <<'REC'
#!/bin/bash
# Lighthouse Analysis Lab recorder: sends file, process and login item events to the lab's router.
N='nc 192.168.1.1 __PORT__'
# The lab's "Move Clock Forward": the router says how far ahead the clock should be and what time that is.
( applied=0
  while true; do
    r=$(/usr/bin/curl -s -m 3 http://192.168.1.1/clock 2>/dev/null)
    off=${r%% *}; t=${r##* }
    if [ -n "$off" ] && [ "$off" != "$applied" ] && [ "$t" -gt 0 ] 2>/dev/null; then
      /usr/sbin/systemsetup -setusingnetworktime off >/dev/null 2>&1
      /bin/date -f %s "$t" >/dev/null 2>&1 && applied=$off
    fi
    sleep 5
  done ) &
# eslogger only counts when it really reports (without Full Disk Access it may start and say nothing).
es_ok() {
  /usr/bin/eslogger exec --format json >/tmp/wt-es.test 2>/dev/null & p=$!
  sleep 2; /usr/bin/true; /bin/ls / >/dev/null; sleep 1
  kill -INT $p 2>/dev/null; sleep 1; kill $p 2>/dev/null
  [ -s /tmp/wt-es.test ]; r=$?; rm -f /tmp/wt-es.test; return $r
}
while true; do
  if es_ok; then
    { echo '#mode es'; /usr/bin/eslogger exec fork create rename unlink close btm_launch_item_add --format json 2>/dev/null \
        | grep --line-buffered -v '"modified":false'; pkill -f "$N"; } | /usr/bin/$N
  else
    { echo '#mode fs'; /usr/bin/fs_usage -w -f filesys,exec 2>/dev/null \
        | grep --line-buffered -E ' (open|creat|rename|renameat|unlink|unlinkat|rmdir|mkdir|link|symlink|exec|execve|posix_spawn|truncate|WrData) '; pkill -f "$N"; } | /usr/bin/$N
  fi
  sleep 2
done
REC
S mkdir -p "/Library/Application Support/Lighthouse Lab Recorder"
S cp /tmp/wt-rec.sh "/Library/Application Support/Lighthouse Lab Recorder/recorder.sh"
S chmod 755 "/Library/Application Support/Lighthouse Lab Recorder/recorder.sh"
cat > /tmp/wt-rec.plist <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>io.lighthouse.lab.recorder</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>/Library/Application Support/Lighthouse Lab Recorder/recorder.sh</string></array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
</dict></plist>
PL
S cp /tmp/wt-rec.plist /Library/LaunchDaemons/io.lighthouse.lab.recorder.plist
S chown root:wheel /Library/LaunchDaemons/io.lighthouse.lab.recorder.plist
S chmod 644 /Library/LaunchDaemons/io.lighthouse.lab.recorder.plist
rm -f /tmp/wt-rec.sh /tmp/wt-rec.plist
H="/Users/$U"
# Every analysis starts clean: nothing reopens its windows at login (Safari's tabs from here would look like the
# analysed program's traffic).
defaults write -g NSQuitAlwaysKeepsWindows -bool false
defaults write com.apple.loginwindow TALLogoutSavesState -bool false
find "$H/Library/Daemon Containers" -maxdepth 6 -name "*.savedState" -path "*Saved Application State*" -exec rm -rf {} + 2>/dev/null
rm -rf "$H/Library/Saved Application State"/*.savedState 2>/dev/null
rm -f "$H/Library/LaunchAgents/io.lab.firstrun.plist" "$H/.lab-firstrun.sh"
step done
sleep 2
S shutdown -h now
"""#

    /// Run on this Mac with the lab Mac's (shut down) data volume mounted: photos, documents and downloads written
    /// straight into the made-up person's folders (inside the lab Mac a script could not: macOS asks before a program
    /// touches Documents, Desktop or Downloads). Argument: the person's home folder on the mounted volume.
    static func life(fullName: String) -> String {
        lifeTemplate.replacingOccurrences(of: "__FULL__", with: fullName)
    }

    private static let lifeTemplate = #"""
#!/bin/bash
H="$1"
# Dates over the last two years (touch also moves the creation date back).
when() { local days=$((RANDOM % ${1:-700} + ${2:-3})); date -v-"${days}"d -v-$((RANDOM % 12))H -v-$((RANDOM % 60))M +%Y%m%d%H%M; }
age() { touch -t "$(when "$@")" "$F" 2>/dev/null; }

# Photos: macOS's own pictures, resized like phone photos.
mkdir -p "$H/Pictures/iPhone" "$H/Desktop" "$H/Documents" "$H/Downloads"
# Login window screenshots Setup Assistant may leave on the desktop.
rm -f "$H/Desktop"/LWScreenShot*
n=4100
for src in /System/Library/Desktop\ Pictures/*.heic /Library/User\ Pictures/*/*.heic; do
  [ -f "$src" ] || continue
  n=$((n + RANDOM % 37 + 3))
  F="$H/Pictures/iPhone/IMG_$n.JPG"
  sips -Z $((1200 + RANDOM % 600)) -s format jpeg -s formatOptions 72 "$src" --out "$F" >/dev/null 2>&1 && age 650
  [ "$n" -gt 4700 ] && break
done
i=0
for f in "$H"/Pictures/iPhone/*.JPG; do
  i=$((i + 1))
  if [ $((i % 4)) -eq 0 ]; then
    F="$H/Desktop/Ekran Resmi $(date -v-$((RANDOM % 90 + 2))d +%Y-%m-%d) $((10 + RANDOM % 13)).$((10 + RANDOM % 49)).$((10 + RANDOM % 49)).png"
    sips -Z 900 -s format png "$f" --out "$F" >/dev/null 2>&1 && age 90
  fi
  if [ $((i % 5)) -eq 1 ]; then F="$H/Downloads/$(basename "$f")"; cp "$f" "$F" && age 300; fi
done

# Documents (Turkish, ordinary life).
doc() { # name, format, text
  local out="$H/$1"; printf '%s\n' "$3" > "$TMPDIR/lab-doc.txt"
  case "$2" in
    txt) cp "$TMPDIR/lab-doc.txt" "$out" ;;
    pdf) /usr/sbin/cupsfilter -i text/plain -m application/pdf "$TMPDIR/lab-doc.txt" > "$out" 2>/dev/null ;;
    *) textutil -convert "$2" -output "$out" "$TMPDIR/lab-doc.txt" >/dev/null 2>&1 ;;
  esac
  F="$out"; age "${4:-600}"
}
doc "Documents/Alışveriş listesi.txt" txt "süt
yumurta
domates, salatalık
peynir (beyaz)
ekmek
deterjan
kahve
zeytin" 40
doc "Documents/Kira sözleşmesi notlar.docx" docx "Kira sözleşmesi – notlar

Ev sahibi: Ahmet Bey
Aylık kira: 18.500 TL, her ayın 5'ine kadar
Depozito: 2 kira
Sözleşme başlangıcı: 1 Eylül
Aidat kiracıya ait.
Kombi bakımı ev sahibinde (yazılı olarak eklensin)."
doc "Documents/CV - __FULL__.pdf" pdf "__FULL__
İstanbul

Deneyim
2021 – bugün   Satış ve operasyon uzmanı
2018 – 2021    Müşteri ilişkileri

Eğitim
İşletme, lisans

Diller: Türkçe (ana dil), İngilizce (iyi)
Bilgisayar: Excel, PowerPoint, temel muhasebe" 500
doc "Documents/Tatil planı.rtf" rtf "Ağustos tatili
- Fethiye 4 gece (otel: denize yakın, kahvaltı dahil)
- Kaş 2 gece
- Araba kiralama: havalimanından
Bütçe: kişi başı 25.000 TL civarı
Yapılacaklar: valiz, güneş kremi, şarj aleti" 300
doc "Documents/Aidat ve faturalar.txt" txt "Elektrik  Kasım  1.240 TL  ödendi
Doğalgaz  Kasım  2.870 TL  ödendi
İnternet  Kasım    549 TL  otomatik
Su        Ekim     410 TL  ödendi
Aidat     Kasım  1.750 TL" 30
doc "Downloads/fatura_2026_11.pdf" pdf "FATURA
Hizmet dönemi: Kasım 2026
Abone no: 4417 2290 18
Tutar: 549,00 TL
Son ödeme tarihi: 25.11.2026" 25
doc "Downloads/kullanim_kilavuzu.pdf" pdf "Kullanım kılavuzu
1. Cihazı prize takın.
2. Uygulamayı açın ve eşleştirin.
3. Güncellemeleri yükleyin." 200
doc "Documents/Notlar.txt" txt "- Pazartesi diş randevusu 14:30
- Annemi ara
- Banka kartı yenileme
- Araba muayenesi şubatta" 15

rm -f "$TMPDIR/lab-doc.txt"
"""#
}
