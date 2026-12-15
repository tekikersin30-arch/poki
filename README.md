# Poki — Jailbreak Gerektirmeyen Otonom iOS Mobil Ekran Kontrol Asistanı Mimarisi

2025–2026 dönemindeki mobil GUI ajan araştırmaları, tek bir uygulamaya özgü kuralların farklı uygulamalara genellenemediğini (*AnyAppBench*, EMNLP 2026) ve kararlı kontrolün **hızlı/sezgisel birincil döngü (System 1)** ile **derin akıl yürütmeli yedek model (System 2)** ayrımına (*UI-TARS-1.5*, *Mobile-Agent-v3 / GUI-Critic-R1*), adım öncesi/sonrası yansıtmaya (*reflection*) ve **Set-of-Mark (SoM)** görsel topraklamasına dayandığını göstermektedir. Poki mimarisi bu ilkeleri, jailbreak gerektirmeyen gerçek iPhone kısıtlarıyla (uygulamalar arası dokunma yalıtımı, SpringBoard `"Yapıştırmaya İzin Ver"` donmaları ve XCUITest metin düşürme hataları) birleştirerek tamamen uygulama-bağımsız kurgulanmıştır.

---

## 1. Altı Ana Çözüm Yöntemi ve Yaşam Döngüsü

### A. Evrensel Uygulama Bulucu ve Doğrudan Başlatıcı
- **(a) Nasıl Çalışır:** Cihazdaki yüklü uygulamaların `(bundleId, localizedName, normalizedTokens)` envanteri başlangıçta bir kez taranır. Kullanıcı girdisi Türkçe eklerden, boşluklardan ve noktalama işaretlerinden arındırılır; aksan katlama (`ı→i, ş→s, ğ→g, ü→u, ö→o, ç→c`) uygulanır. Tam eşleşme yoksa **Jaro-Winkler** ve **Damerau-Levenshtein** birleşik skoruyla (`>= 0.82`) en yakın uygulama bulunur ve `bundleId` üzerinden Spotlight'a veya ana ekrana düşmeden doğrudan öne getirilir. Başarılı eşleşmeler `(rawQuery → bundleId)` olarak kalıcı önbelleğe yazılır.
- **(b) İşlem Öncesi Silinecekler:** Yeni bir başlatma niyeti geldiğinde önceki başarısız başlatma denemesine ait geçici `searchCandidates` listesi ve eski aktif uygulama kilit bayrağı sıfırlanır.
- **(c) İşlem Sonrası Temizlenecekler:** Uygulama öne geldiği doğrulandıktan sonra ham ses/metin sorgu tamponu ve aday skorlama dizisi bellekten düşürülür; yalnızca onaylı eşleşme önbellekte tutulur.
- **(d) iPhone'a Özgü İstisnalar:** iOS'ta üçüncü parti bir uygulama diğer uygulamaları doğrudan listeleyemez; bu tarama Mac köprüsü (`devicectl` / `pymobiledevice3` / WDA) veya App Intents kataloğu üzerinden yapılır. Kilitli ekranda veya `Guided Access` açıkken doğrudan başlatma başarısız olur; `SpringBoard` ön plandaysa kilit durumu raporlanıp döngü durdurulur.

### B. Ekran Görüntüsü Üzerine Numara Basma (Set-of-Mark) ve Güvenli İç Nokta
- **(a) Nasıl Çalışır:** Öncelikle erişilebilirlik ağacındaki (AX) tıklanabilir/yazılabilir öğeler toplanır. Ağaç boşsa, yetersizse veya oyun/Canvas/`WKWebView` yüzeyi tespit edilirse görsel taramaya (OCR + kenar/kontur tabanlı UI kutusu tespiti) geçilir. Her öğeye `1`'den başlayan indeks basılır. Dokunma noktası olarak kutunun geometrik ortası değil; komşu kutularla kesişim bölgelerinden uzaklaştırılmış **Güvenli İç Nokta (Safe Inner Point)** hesaplanır (ızgara örneklemesiyle komşu kenarlara en uzak iç piksel seçilir).
- **(b) İşlem Öncesi Silinecekler:** Yeni ekran yakalanmadan önce bir önceki adıma ait SoM etiketli görsel tamponu, `elementMap[Int: ScreenElement]` sözlüğü ve geçici OCR kutuları tamamen silinir.
- **(c) İşlem Sonrası Temizlenecekler:** Model bir numara seçip hamle yürütüldüğünde mevcut adımın ham ekran görüntüsü ve SoM katmanı serbest bırakılır; ancak sonraki adımlarda gerekecek tekil veriler (doğrulama kodu, kişi adı, tutar vb.) `MemoryPages` içinde **1 satırlık özet nota** aktarılır.
- **(d) iPhone'a Özgü İstisnalar:** Dynamic Island, üst durum çubuğu (`y < 59pt`) ve alt Home Indicator (`y > H - 34pt`) alanlarındaki öğeler güvenli dokunma maskesinden çıkarılır. Şifre/ödeme ekranlarında (Apple Pay, Passcode) iOS ekran görüntüsünü siyah veya sansürlü verir; bu durum tespit edildiğinde görsel tarama yerine kullanıcıya devredilir.

### C. iPhone'a Özgü 3 Aşamalı Akıllı Geri Sarma ve Ad Bazlı Kara Liste
- **(a) Nasıl Çalışır:** Yanlış ekrana girildiğinde sistemde evrensel bir "Geri" tuşu olmadığı için sırayla şu 3 aşama uygulanır:
  1. **Güvenli Sol Kenar Kaydırma:** Sistem kenar menülerini veya Denetim Merkezi'ni tetiklememek için dikey orta bölgeden (`y = 0.50 * H`), sol kenarın hemen içinden (`x: 0.03 * W → 0.65 * W`) sağa sürükleme yapılır.
  2. **Genel Kapatma Düğmesi Arama:** Ekran değişmezse (ör. tam ekran modal veya reklam), yalnızca genel kapatma kalıpları (`Kapat`, `İptal`, `Vazgeç`, `Bitti`, `Done`, `Close`, `Cancel`, `X`) aranır.
  3. **Hedef Uygulamayı Yeniden Öne Getirme:** İlk iki aşama başarısız olursa mevcut ekran terk edilip hedef `bundleId` yeniden başlatılır.
  - Başarısız olan öğeler sayfa yenilenince SoM numaraları kaydığı için numarayla değil, **`(normalizedLabel, role, quantizedGridBucket)`** anahtarıyla kara listeye alınır.
- **(b) İşlem Öncesi Silinecekler:** Geri sarma başlatılmadan önce bekleyen ileri yönlü alt-hedef kuyruğu temizlenir.
- **(c) İşlem Sonrası Temizlenecekler:** Doğru ekrana dönüldüğünde geçici geri sarma sayacı sıfırlanır; ancak ad+konum bazlı kara liste hedef görev bitene kadar korunur.
- **(d) iPhone'a Özgü İstisnalar:** Sağdan sola (RTL) arayüzlerde veya yatay kaydırmalı karusellerde sol kenar kaydırması sayfa değiştirmez; üst sol köşeye (`y < 100pt`) dokunmak Bildirim Merkezi'ni açabileceği için kaydırma başlangıcı daima güvenli orta dikey banda sabitlenir.

### D. Yükleme Animasyonu Ayırıcı ve Yedek Modele Devretme
- **(a) Nasıl Çalışır:** Bir hamle sonrası ekran hemen okunmaz. Ardışık iki kare arasındaki **algısal fark (dHash / piksel fark oranı)** ve AX yükleme göstergeleri (`ActivityIndicator`, `ProgressView`) izlenir. Kareler arası değişim eşik değerin (`%0.8`) altına düşüp 2 ardışık örnekte (`2 × 250ms`) sabitlenene kadar ekran "durulmuş" sayılmaz. Durulmuş aynı ekranda **2 kez üst üste** ilerleme sağlanamazsa: uzun sohbet geçmişi temizlenir, **System 2 (güçlü yedek model)** çağrılır. Yedek modele yalnızca **1 satırlık görev hedefi** ve **başarısız 2 hamle ("YASAKLI")** verilir. Yedek model düğümü çözdüğünde ürettiği hamle uygulanır, öğrenilen kural varsa 1 satır olarak kaydedilir ve hızlı ana modele (System 1) dönülür.
- **(b) İşlem Öncesi Silinecekler:** Yedek modele devrederken birincil modelin uzun çok-turlu mesaj geçmişi ve eski SoM görselleri atılır; modele temiz bağlam açılır.
- **(c) İşlem Sonrası Temizlenecekler:** Yedek model hamlesi başarılı olduğu anda yedek modelin ağır bağlamı ve akıl yürütme izi tamamen silinir.
- **(d) iPhone'a Özgü İstisnalar:** iOS'ta imleç yanıp sönmesi (caret blink) veya arka plan canlı duvar kağıdı küçük piksel farkı yaratır. Bu nedenle fark ölçümünde aktif metin imleci ve saat/pil alanı (durum çubuğu) maskelenir.

### E. Doğrulamalı Kopyala-Yapıştır ve Onay Kilidi
- **(a) Nasıl Çalışır:** Harf harf yazma iOS'ta yavaş olduğu ve fiziksel iOS cihazlarda XCUITest karakter düşürme hataları görülebildiği için yapıştırma ana yoldur:
  1. Kullanıcının mevcut panosu `clipboardBackup` değişkenine yedeklenir.
  2. Hedef metin kutusuna dokunulur; bağlam menüsü açılmazsa sırayla **çift dokunuş** veya **basılı tutma (`0.6s`)** denenir.
  3. İstenen metin panoya konur, `Yapıştır` (`Paste`) seçilir. iOS `"Yapıştırmaya İzin Ver"` (`Allow Paste`) uyarısı çıkarsa otomatik onaylanır.
  4. **Doğrulama:** Metin kutusunun AX `value` niteliği veya kırpılmış OCR alanı okunarak metnin kutuda gerçekten göründüğü doğrulanır; doğrulanmadan geçici pano silinmez. Yapıştırma engellenirse (`secureTextEntry` vb.) otomatik olarak harf harf yazmaya düşülür.
  5. **Onay Kilidi (`ApprovalGate`):** Okuma, özetleme veya kullanıcıya sorma görevlerinde mesaj gönderme ve sohbete yazma araçları varsayılan olarak kilitlidir; kullanıcıdan açık onay gelmedikçe kilidi açacak yetki jetonu üretilmez.
- **(b) İşlem Öncesi Silinecekler:** Önceki yazma denemesinden kalan geçici pano bayrağı ve eski doğrulama önbelleği temizlenir.
- **(c) İşlem Sonrası Temizlenecekler:** Yapıştırma doğrulandığı anda `clipboardBackup` geri yüklenir, geçici metin tamponu ve tek kullanımlık onay jetonu imha edilir.
- **(d) iPhone'a Özgü İstisnalar:** iOS 16–26'da `com.apple.springboard` üzerindeki `"Allow Paste"` sistem uyarısı XCUITest'te zaman zaman yanıt vermeyebilir veya uygulamayı 40–50 saniye dondurabilir. Bu yüzden köprü katmanında ilk denemede SpringBoard üzerinden buton aranır, yanıt alınamazsa önceden bilinen sistem uyarı koordinatına donanım/HID dokunuşu gönderilir; kalıcı çözüm için iOS Ayarlar → Uygulama → *Diğer Uygulamalardan Yapıştır → İzin Ver* ayarı önerilir.

### F. Tek Adım Kuralı ve Kısa Hafıza Yönetimi
- **(a) Nasıl Çalışır:** Modelin tek yanıtta birden fazla hamle zincirlemesi (`dokun + yaz + gönder`) mimari düzeyde yasaktır (`ActionPlan` tek `AgentAction` döndürür). Her döngüde: `Gözlemle (SoM) → Tek Hamle Seç → Uygula → Durulmayı Bekle → Yansıt (ActionReflector) → 1 Satır Not Güncelle` sırası izlenir. Uzun konuşma geçmişi yerine yalnızca son 3–5 adımı özetleyen **1 satırlık ilerleme notları** taşınır.
- **(b) İşlem Öncesi Silinecekler:** Her adım başında önceki adımın ham ekran verisi ve geçici aksiyon sonucu silinir.
- **(c) İşlem Sonrası Temizlenecekler:** Görev tamamlandığında geçici adım notları sıfırlanır; yalnızca yeniden kullanılabilir evrensel kalıp varsa `MemoryPages` içine 1 satır kural olarak yazılır.
- **(d) iPhone'a Özgü İstisnalar:** Klavye açılış animasyonu (~300–450 ms) ve otomatik düzeltme öneri çubuğu (QuickType) ekran yüksekliğini anlık değiştirir; tek adım kuralı sayesinde klavye tamamen oturduktan sonra bir sonraki SoM haritası çıkarılır.

---

## 2. Modüler Swift Mimarisi ve Entegrasyon Planı

Sekiz modül arasındaki veri akışı tek yönlü ve çakışmasızdır (`Poki.swift` içinde çekirdek sınıflar yer almaktadır):

- **`Core`**: Ortak veri tipleri (`ActionKind`, `ScreenElement`), `ApprovalGate` (yazma kilidi) ve `AgentError`.
- **`Routines`**: `UniversalAppFinder` (normalizasyon, Jaro-Winkler + Damerau-Levenshtein, `bundleId` önbelleği) ve doğrudan başlatıcı.
- **`Screen`**: `ScreenSettleDetector` (maskeli dHash durulma), `SafeInnerPointCalculator` (komşulardan uzak iç nokta + SoM numara basımı + OCR fallback).
- **`StateGraph`**: Ekran parmak izi, ad+konum bazlı `ElementBlacklist` ve 3 aşamalı `StateGraphBacktracker`.
- **`Humanize`**: `VerifiedClipboardManager` (pano yedekleme/geri yükleme, dokunma→çift dokunma→basılı tutma eskalasyonu, Allow Paste aşma, metin doğrulama, harf harf düşüş).
- **`ActionReflector`**: Hamle öncesi/sonrası ekran farkını ve metin girişini doğrulayarak ilerleme kararı üretir.
- **`MemoryPages`**: Adım sıfırlama, 1 satırlık ilerleme notu (`rollingNote`) ve 1 satırlık öğrenilmiş kurallar.
- **`PiLoop`**: System 1 / System 2 orkestratörü; tek adım kuralını zorlar, 2 başarısızlıkta `MemoryPages` geçmişini temizleyip yasaklı 2 hamleyle System 2'ye devreder.

---

## 3. Jailbreak Olmadan Gerçek iPhone Çalıştırma Seçenekleri

| Yöntem | Hız ve Gecikme | Bakım Maliyeti | Yetenekler | iPhone Kısıtları ve Engeller |
| :--- | :--- | :--- | :--- | :--- |
| **iOS Kestirmeler / App Intents** | Çok hızlı (~100 ms) | Düşük | Uygulamanın dışa açtığı eylemleri doğrudan tetikler | Başka uygulamanın ekranına dokunamaz, kaydıramaz veya yazı yapıştıramaz |
| **Mac + XCUITest / WDA Köprüsü** | Orta (~350–700 ms) | Yüksek (7 günlük imzalama veya ücretli Developer hesabı) | Tam AX ağacı okuma, dokunma, `bundleId` ile başlatma | Xcode/iOS güncellemelerinde kırılır; fiziksel cihazda metin düşürme ve `"Allow Paste"` donması yaşanabilir |
| **macOS iPhone Mirroring + CGEvent** | Hızlı (~200–400 ms) | Orta | Mac penceresi üzerinden Accessibility/OCR + `CGEvent` ile fare/klavye kontrolü | Tek Mac ve tek Apple ID'ye bağlıdır; kilit ekranı veya DRM/Apple Pay ekranları yansıtılmaz |
| **Harici USB HID (ESP32-S3)** | Çok hızlı (~120–250 ms) | Düşük–Orta (tek seferlik donanım + firmware) | İmzalamasız, jailbreaksiz donanım düzeyinde fare/klavye enjeksiyonu; `Allow Paste` dahil sistem uyarılarını aşar | AssistiveTouch ve ekran yansıtma gerekir; DRM/parola ekranları yansımaz; USB-C portunu meşgul eder |

**Önerilen Mimari Tercih:** Geliştirme ve derin AX ağacı doğrulaması için **Mac + XCUITest/WDA**; imzalama derdi olmadan gerçek cihazda kesintisiz, sistem uyarılarına takılmayan otonom çalıştırma için ise **USB HID + Ekran Yansıtma** (veya Mac bağımlılığı sorun değilse **iPhone Mirroring + OCR/CGEvent**) katmanının `DeviceDriver` protokolü arkasına bağlanması en kararlı sonucu verir.


---

## 4. Kaynak Koddaki Karşılığı (PokiAgent)

Sekiz modül `native/ios/PokiCore/Sources/PokiAgent/` altında, `Package.swift` içindeki `PokiAgent` hedefi olarak durur. Hepsi Foundation-only'dir (UIKit/CoreGraphics yok), Linux'ta derlenir. İsimler PokiCore'un kendi türleriyle çakışmasın diye `Poki…` öneki taşır; cihaz tarafı `PokiDeviceDriver`, model tarafı `PokiDecisionModel` protokolünün arkasındadır.

| README modülü | Dosya | Ana türler |
| :--- | :--- | :--- |
| **Core** | `PokiAgent/Core.swift` | `PokiAction`, `PokiElement`, `PokiPoint/Rect/Size/Frame`, `PokiSnapshot`, `PokiDeviceDriver`, `PokiDecisionModel`, `PokiApprovalGate` |
| **Routines** | `PokiAgent/Routines.swift` | `PokiTextNormalizer`, `PokiAppFinder` |
| **Screen** | `PokiAgent/Screen.swift` | `PokiSafePoint`, `PokiScreenNumberer`, `PokiSettleDetector`, `PokiScreenReader`, `PokiLoadingDetector`, `PokiCriticalNote` |
| **StateGraph** | `PokiAgent/StateGraph.swift` | `PokiStateGraph` |
| **Humanize** | `PokiAgent/Humanize.swift` | `PokiVerifiedClipboard` |
| **ActionReflector** | `PokiAgent/ActionReflector.swift` | `PokiActionReflector` |
| **MemoryPages** | `PokiAgent/MemoryPages.swift` | `PokiShortMemory` |
| **PiLoop** | `PokiAgent/PiLoop.swift` | `PokiPiLoop` |
| Cihaz sürücüsü | `PokiAgent/WDADriver.swift` | `PokiWDADriver` (PokiCore `Runner` üzerinde WDA) |

Kök `Poki.swift` emekliye ayrıldı; yalnızca bu eşlemeyi gösteren bir not bırakıldı.

**Kullanım iskeleti:**

```swift
let runner = Runner(url: URL(string: "http://127.0.0.1:8100")!)
let driver = PokiWDADriver(runner: runner)
driver.appInventory = { await InstalledApps.shared.listApps() }   // uygulama envanteri
let loop = PokiPiLoop(driver: driver, model: myModel)
let out = try await loop.run(goal: "WhatsApp'ta Ayşe'ye yarın 14:00'te buluşalım yaz", userApprovedWrite: true)
```

**Derleme:** `swift build --package-path native/ios/PokiCore`
