# PCFixer

<img src="assets/pcfixer-logo.png" alt="PCFixer logosu, turkuaz halka içindeki beyaz kuzgun" width="176" height="176">

Windows 10 ve Windows 11 için Türkçe bakım ve tanı aracı. Sistem sağlığını ölçer, raporlar ve oyun performansını kare süreleri üzerinden karşılaştırır. CBS sıkıştırması, güç planı ve ekran yenileme hızı için geri alma sunar.

- **Bağımlılık yok.** Windows PowerShell 5.1 ve `pcfixer.cmd` yeterlidir. Kurulum, paket yöneticisi ve arka plan hizmeti gerekmez.
- **Önce ölç, sonra değiştir.** Tanı işlemleri salt okunurdur. CBS sıkıştırması ve güç planı değişiklikleri yönetici yetkisi, doğrulanmış geri yükleme noktası ve işlem günlüğü gerektirir. Ekran denemesi ayrı bir koruma işlemi ve kullanıcıya ait geri alma kaydı kullanır.
- **Her adım raporlanır.** Atlanan adımların nedeni rapora yazılır.

## İçindekiler

1. [Hızlı başlangıç](#hızlı-başlangıç)
2. [Otomatik bakım](#otomatik-bakım)
3. [Komut başvurusu](#komut-başvurusu)
4. [Derin tanı](#derin-tanı)
5. [Oyun performansı](#oyun-performansı)
6. [Güvenlik modeli ve kurtarma](#güvenlik-modeli-ve-kurtarma)
7. [Doğrulama ve testler](#doğrulama-ve-testler)
8. [Bilinen sınırlar](#bilinen-sınırlar)

## Hızlı başlangıç

**Gereksinimler:** Windows 10 veya 11, Windows PowerShell 5.1 (Windows ile birlikte gelir). `pcfixer.cmd` yönetici yetkisini kendisi ister, elle yönetici CMD açmanız gerekmez.

```cmd
git clone https://github.com/Poledrops/PcFixer.git
cd PcFixer
pcfixer.cmd
```

Açılış ekranında:

| Tuş | İşlev |
| --- | --- |
| **1** | Oyun tanısını, ekran yenileme denemesini ve sistem bakımını başlatır |
| **2** | Hızlı kontrolü açar |
| **3** | Çökme ve sistem olayları çizelgesini açar |
| **4** | Sorunumu bul menüsünü açar |
| **0** | Güvenli çıkış |
| **M** | Ayrıntılı menü (seçenek numarası + Enter). `*` yönetici gerektiren işlemleri işaretler. |

Başlatıcı `RemoteSigned` politikasını yalnızca kendi PowerShell işleminde kullanır. Kurumsal yürütme politikaları önceliğini korur. Kuruluşunuz kod imzası gerektiriyorsa betikleri dağıtmadan önce imzalayın. [Windows PowerShell yürütme ilkeleri](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies?view=powershell-5.1)

`pcfixer.cmd` standart oturumda açılırsa kendini **yönetici olarak yeniden başlatır** (UAC onayı ister, yeni pencere `cmd /k` ile açık kalır). `-Action QuickCheck`, `-Action IncidentTimeline`, `-Action Troubleshoot`, `-Action Verify`, `-Action Gaming`, `-Action GameBenchmark`, `-Action Compare` ve `-Action DisplayRefresh` komutları standart oturumda çalışır. Yükseltmeyi atlamak için `set PCFIXER_NO_ELEVATE=1` kullanın. Onay verilmezse program başlamaz. Yükseltilen pencerenin çıkış kodu çağırana iletilmez. Yönetici CMD'de çalıştırılan bir Windows denetimi bulgu bildirirse PCFixer çıkış kodu 1 döndürür.

**Hızlı kontrol** yerel sabit sürücülerin boş alanını, Defender ve güvenlik duvarı durumunu, Windows Update'in yeniden başlatma gereksinimini ve en yeni beş seçili sistem olayını gösterir.

**Çökme ve sistem olayları çizelgesi** mavi ekran, beklenmedik kapanma, donanım ve disk olaylarını en yeniden eskiye sıralar. Saat sorusunda Enter varsayılan olarak son yedi günü gösterir. Olayın yerel saatini `2026-12-01 20:15` biçiminde girerek o dakikanın 15 dakika öncesini ve sonrasını inceleyebilirsiniz. Görünüm en çok 100 olay gösterir ve günlük kapsamı eksikse bunu bildirir. Saat, olay türü, kaynak ve olay kimliği gösterilir.

### Sorunumu bul

- **Yavaş açılıyor.** Windows günlüğünde varsa son beş açılış süresini ve başlangıç envanterini gösterir. Bir sonraki adım olarak Görev Yöneticisi’ndeki başlangıç etkisi sütununa yönlendirir.
- **Disk doluyor.** Seçilen yerel sabit sürücünün boş alanını ve ölçülen en büyük klasörleri gösterir. İlk tarama ölçümü kaydeder. Aynı sürücü tekrar tarandığında boş alan farkını ve karşılaştırılabilen klasörlerdeki büyümeyi gösterir. Listeden bir klasörü Dosya Gezgini’nde açabilirsiniz.
- **Kendi kendine kapanıyor.** Kapanma saati verilirse olayın 15 dakika öncesi ve sonrası incelenir. Mavi ekran, donanım, depolama ve beklenmedik kapanma kayıtlarına göre bir sonraki adım gösterilir.
- **Oyun takılıyor.** Açık pencerelerden oyunu seçin veya işlem kimliğini girin. PresentMon kare süreleriyle CPU, oyun GPU’su, RAM ve disk kuyruğu ölçümleri aynı zaman çizelgesine yerleştirilir. Eşiği geçen kareler arasından en uzun 12 kare incelenir. Özet, o karelerle çakışan örnekleri diğer örneklerle karşılaştırır ve tekrar ölçümü önerir.

Disk taraması ana dosya akışları için diskte ayrılan alanı ölçer. Sıkıştırılmış ve seyrek dosyalarda ayrılan alan sorgulanır. Birden çok sabit bağlantısı olan dosyaların alanı klasörlere yüklenmeden toplamda bir kez gösterilir. İlk üç klasör düzeyi listelenebilir ve üst klasörler alt klasörlerinin ölçümünü içerir. Yeniden ayrıştırma noktaları ve çevrimdışı girişler atlanır. Erişim hataları ve süre veya giriş sınırı kısmi sonuç üretebilir. Eski taramalarla sürücünün boş alan farkı karşılaştırılabilir. Klasör büyümesi için sabit bağlantı bilgisi içeren iki tarama gerekir. Bir klasörün veya alt klasörlerinin iki taramadan birinde birden çok sabit bağlantısı olan dosya içermesi, o klasörü büyüme karşılaştırmasının dışında bırakır. Geçmiş her sürücü için tek ölçüm olarak `%LOCALAPPDATA%\PCFixer` altında tutulur. Klasör yollarının SHA-256 özetleri geçmiş dosyasına kaydedilir. `-Json` çıktısı mevcut taramada gösterilen klasör yollarını içerir.

```cmd
pcfixer.cmd -Action Troubleshoot -Symptom Startup -EventDays 14
pcfixer.cmd -Action Troubleshoot -Symptom DiskSpace -DriveLetter C
pcfixer.cmd -Action Troubleshoot -Symptom UnexpectedShutdown -IncidentTime "2026-12-01 20:15" -Json
pcfixer.cmd -Action Troubleshoot -Symptom GameStutter
```

Oyun tanısında standart CMD ile PresentMon konsol uygulamasının yolunu vererek kaydı başlatabilirsiniz. Yönetici menüsünde tanı, ikinci CMD penceresinde çalıştırılacak kayıt komutunu gösterir. İsteğe bağlı `-ReportPath` ölçümleri ve ham Windows sayaçlarının zaman aralıklarını JSON olarak kaydeder. RAM ve disk kuyruğu anlık ölçümlerdir. CPU ve GPU kullanımı ile disk aktarım hızı iki sayaç örneği arasındaki ortalamadır. Zamanı doğrulanamayan veya kare kaydının dışına taşan ölçümler karşılaştırmaya katılmaz.

```cmd
pcfixer.cmd -Action Troubleshoot -Symptom GameStutter -ProcessId 1234 -PresentMonPath "C:\Araclar\PresentMon.exe" -DurationSeconds 30 -Path "oyun.csv" -ReportPath "takilma.json"
```

## Otomatik bakım

```cmd
pcfixer.cmd -Action AutoMaintenance
```

Yönetici yükseltmesi atlandığında (`PCFIXER_NO_ELEVATE=1`) standart CMD'de donanım, güvenlik, depolama ve performans ölçümleri ile temizlik önizlemesi çalışır. Yönetici CMD'de ek olarak yarım kalan işlemlerin kurtarılması, Windows bütünlük ve disk taramaları yapılır. Adımlar şu sırayla çalışır:

| # | Adım | Yönetici | Not |
| --- | --- | --- | --- |
| 1 | Sistem ve donanım | Hayır | Donanım, bellek, disk, ağ ve başlangıç profili. Denetime uygun yerel birimler burada belirlenir. |
| 2 | Güvenlik ve güncelleme | Hayır | Güvenlik bulguları ve Windows Update yeniden başlatma durumu. |
| 3 | Disk ve kurtarma sağlığı | Hayır | Fiziksel disk envanteri, BitLocker, Sistem Geri Yükleme. |
| 4 | İşlem kurtarma | Evet | Yarım kalan PCFixer işlemlerini geri alır. |
| 5 | Performans sayaçları | Hayır | 5 örnek, 1 saniye aralıkla. |
| 6 | Oyun ve grafik tanısı | Hayır | GPU, çekirdek yükü, DPC/ISR, arka plan süreçleri, grafik özellikleri ve kararlılık olayları. |
| 7 | Ekran yenileme hızı | Hayır | Mevcut çözünürlükte en yüksek sınanan hız. Menüden başlatılan bakımda uygun birincil ekran için 15 saniyelik deneme. |
| 8 | Windows bütünlüğü | Evet | DISM ve SFC taraması. |
| 9 | Bileşen deposu | Evet | DISM bileşen deposu analizi. |
| 10 | Disk denetimi | Evet | Hazır yerel sabit NTFS birimlerinde salt okunur CHKDSK. Otomatik akışta disk sağlığı uyarısı tek başına denetimi engellemez. |
| 11 | Disk optimizasyon analizi | Evet | Disk denetimini geçen birimlerde Windows analizi. |
| 12 | Sürücü durumu | Hayır | Ekran, ağ, ses, Bluetooth ve depolama sürücülerinin sürüm, tarih ve imza durumu. |
| 13 | Pil sağlığı | Hayır | Dizüstünde tasarım kapasitesine göre aşınma ve döngü sayısı. Pil yoksa `Atlandı`. Aşınma %30 ve üzerinde PDF'te uyarıdır. |
| 14 | Geri alınabilir CBS temizliği | Kısmen | Standart CMD'de ve `-Manifest` ile güç planı istendiğinde önizleme. Diğer yönetici bakımlarında gerekli denetimler başarılıysa ve yeniden başlatma beklenmiyorsa uygulanır. |
| 15 | Ölçüme dayalı güç planı denemesi | Evet | `-Manifest` ile ve başarılı ön denetimlerden sonra çalışır. |

Yönetici gerektiren adımlar, yükseltme atlanan standart oturumlarda `Atlandı` olarak raporlanır.

### PDF raporu

Bakım bittiğinde PCFixer **PDF raporunu masaüstüne** `PCFixer-Bakim-Raporu-yyyyMMdd-HHmmss.pdf` adıyla kaydeder. Rapor A4 boyutunda, Türkçe ve sayfa numaralıdır. CMD ve PDF’in ilk sayfasındaki **Şimdi ne yapmalıyım?** özeti en fazla üç bulgu gösterir. Kritik bulgular önce gelir ve her bulgunun yanında dayanağı ile sıradaki adım yer alır. Ayrıntılı raporda şu bölümler bulunur.

1. Genel değerlendirme (sağlıklı / eksik ölçüm / uyarı / kritik) ve özet kartları
2. Bakım adımları, durum dağılımı grafiği ve Windows araçlarının sonuçları
3. Sistem özeti, bellek ve disk doluluğu
4. Performans ölçümü (işlemci, disk hızı, kullanılabilir bellek grafikleri)
5. Güvenlik ve kararlılık (Defender, güvenlik duvarı, olay sinyalleri)
6. Sürücü durumu (pil varsa pil durumu dahil)
7. Öneriler

Defender veya güvenlik duvarının kapalı olması **kritik** olarak değerlendirilir. Boş alan %10 altındaysa kritik, %20 altındaysa **uyarı** verilir. Bellek kullanılabilirliği %10 altında veya commit %85 üstündeyse uyarı verilir. NTFS 55/98 olayları, Windows'un kaydettiği düzeltilemeyen disk okuma veya yazma hataları, seçili donanım, güç ve çökme olayları ile imzasız sürücüler uyarıdır. Okunamayan ölçümler, doğrulanmış uyarılarla birlikte gösterilir.

Okunamayan kaynaklar genel değerlendirmede listelenir. Doğrulanmış uyarı ve kritik bulgular varsa bunlar önceliğini korur. DISM, SFC ve CHKDSK sonuçları PDF, HTML ve JSON raporlarında ayrı satırlarda gösterilir. Sonuçlarda denetimin adı, ilgili birim, araç çıkış kodu, bulgu ve sıradaki adım bulunur. SFC sonuç iletisi İngilizce ve Türkçe için tanınır. Tanınmayan iletiler **Eksik ölçüm** olarak kaydedilir.

PDF, Windows ile gelen Microsoft Edge'in başsız modu ile üretilir. Varsayılan masaüstü PDF'i üretilemezse bakım sonucu korunur ve çıktı hatası bildirilir. `-ReportPath` ile istenen rapor üretilemezse komut hata kodu döndürür. Mevcut bir dosyanın üzerine yazılmaz. Yükseltmenin atlandığı standart oturumda DISM, SFC ve CHKDSK raporda `Atlandı` görünür.

```cmd
pcfixer.cmd -Action AutoMaintenance                                      & rem PDF masaüstüne
pcfixer.cmd -Action AutoMaintenance -ReportPath "C:\Raporlar\bakim.pdf"  & rem PDF istenen yola
pcfixer.cmd -Action AutoMaintenance -ReportPath "C:\Raporlar\bakim.html" & rem HTML/JSON + masaüstü PDF
pcfixer.cmd -Action AutoMaintenance -NoPdf                               & rem PDF üretme
pcfixer.cmd -Action AutoMaintenance -Json -NoPdf                         & rem JSON'u konsola yaz
```

`-ReportPath` `.pdf`, `.html` (tek dosya, açık/koyu tema) veya `.json` kabul eder. Klasör önceden var olmalıdır. Ayrıntılı menüden başlatılan bakım da aynı parametreleri kullanır.

`-Json` bakım raporunu standart çıktıya yazar ve mevcut CMD yetkileriyle çalışır. Yönetici denetimleri için komutu yönetici CMD'de başlatın. `-ReportPath` yolu bakım başlamadan doğrulanır. JSON ve HTML, değerlendirme maddeleriyle birlikte disk, bellek ve pil ölçümlerini ve rapor dosyalarının sonucunu gösterir. Etkileşimli güç planı ve ekran denemelerini ayrı komutla başlatın.

### Bakım geçmişi

Tamamlanan her otomatik bakım `%LOCALAPPDATA%\PCFixer\history.json` dosyasına genel durum, eksik ölçüm alanları, uyarı sayıları, birim boş alanı ve bellek bilgisi içeren bir özet ekler. En çok 50 kayıt tutulur. Durdurulan bakımlar geçmişe eklenmez. Önceki bakımla karşılaştırmada önce kritik bulgu sayısı değerlendirilir. Ölçüm kapsamı değişmişse fark tablosu bunu gösterir. Geçmiş yazılamazsa bakım devam eder.

Eşzamanlı bakım çalıştırmaları geçmişi sırayla günceller. Var olan dosya tek adımda değiştirilir. JSON veya kayıt yapısı bozuksa özgün dosya aynı klasörde `history.json.corrupt.*` adıyla saklanır. Okunabilen geçerli kayıtlar yeni geçmişe taşınır.

PDF ve HTML bakım raporlarındaki **Son 30 günün bakım trendi** bölümünde sürücü başına boş alan yüzdesiyle uyarı ve kritik bulgu sayısı aynı tarih ölçeğinde görünür. Grafik, yerel saate göre her günün son bakım kaydını kullanır. Önceki kayıtların grafiğini yeni bir bakım çalıştırmadan HTML olarak dışa aktarabilirsiniz.

```cmd
pcfixer.cmd -Action History -Json
pcfixer.cmd -Action History -ReportPath ".\bakim-gecmisi.html"
```

### Hata davranışı

Bir adım hata verirse sonraki bağımsız adımlar sürer. CHKDSK bulgu bildirirse veya taramayı tamamlayamazsa o birim optimizasyon analizine alınmaz. Sistem biriminin disk denetimi veya Windows bütünlüğü doğrulanamadığında bunlara bağlı yazma işlemleri atlanır. Araç denetimi tamamlayamadığında rapor `Failed` olarak işaretlenir.

Menüde çalışırken **0** güvenli durdurmayı ister. İstek ekranda görünür ve etkin adım bitince bakım durur. Windows araçları beklerken geçen süre 30 saniyede bir gösterilir. Bir araç iki saatte sonucu doğrulayamazsa PCFixer başlattığı süreci kapatmayı dener, zaman aşımını raporlar ve sonraki Windows taramalarını ve bu taramalara bağlı değişiklikleri erteler.

[CHKDSK](https://learn.microsoft.com/windows-server/administration/windows-commands/chkdsk) · [SFC](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/sfc) · [Checkpoint-Computer](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/checkpoint-computer?view=powershell-5.1)

## Komut başvurusu

Tüm komutlar `pcfixer.cmd -Action <Ad>` biçimindedir. Raporlayan komutlar `-Json` kabul eder.

| İşlem | Örnek | Kapsam |
| --- | --- | --- |
| Sistem profili | `-Action Profile -Json` | Windows sürümü, CPU, GPU, sürücü, anakart, bellek, disk, ağ, başlangıç girdileri ve öneriler |
| Birleşik sağlık denetimi | `-Action FullAudit -EventDays 14 -Json` | Profil, güvenlik, olay eğilimleri, disk güvenilirliği ve kurtarma durumu |
| Hızlı kontrol | `-Action QuickCheck -Json` | Disk alanı, güvenlik, yeniden başlatma ve son beş seçili olay |
| Olay çizelgesi | `-Action IncidentTimeline -EventDays 7` | Seçili sistem olayları. `-IncidentTime "2026-12-01 20:15"` belirli bir yerel saate odaklanır. `-Json` desteklenir. |
| Sorunumu bul | `-Action Troubleshoot -Symptom DiskSpace` | `Startup`, `DiskSpace`, `UnexpectedShutdown` veya `GameStutter` tanısı. `-Json` desteklenir. |
| Uygulama doğrulaması | `-Action Verify -Json` | Test paketleri, canlı raporlar, sağlayıcı erişimi ve doğrulama sınırları |
| Güvenlik ve olaylar | `-Action Health -EventDays 7` | Defender, güvenlik duvarı ilkesi, Windows Update yeniden başlatma durumu, sistem olayları |
| Depolama sağlığı | `-Action StorageHealth -Json` | Disk güvenilirlik sayaçları, BitLocker durumu, geri yükleme noktası özeti |
| Süreç zaman serisi | `-Action ProcessTrace -ProcessId 1234 -DurationSeconds 30 -IncludeGpu -Json` | Süreç CPU zamanı, çekirdek eşdeğeri, özel bellek, çalışma kümesi, isteğe bağlı GPU ve G/Ç |
| Canlı sayaçlar | `-Action Performance -Json` | CPU, GPU motoru, bellek, disk G/Ç ve sayaç erişilebilirliği |
| Bellek tanısı | `-Action Memory` | Fiziksel bellek, commit baskısı, sayfalama, özel çalışma kümeleri |
| Ağ tanısı | `-Action Network -ProbeGateway` | Bağlantı yapılandırması ve isteğe bağlı yerel ağ geçidi gecikmesi |
| Başlangıç tanısı | `-Action Startup` | Başlangıç girdileri ve seçili hizmetlerin durumu |
| Disk türü ve sağlık | `-Action Disk` | SSD, NVMe, HDD ayrımı, eşleme güveni, birim uygunluğu |
| Disk denetimi | `-Action DiskCheck -DriveLetter C` | **Yönetici.** CHKDSK durum taraması |
| Optimizasyon analizi | `-Action DiskOptimization -DriveLetter C` | **Yönetici.** Uygun yerel NTFS birimlerinde `defrag /A` analizi |
| Bütünlük denetimi | `-Action Integrity` | **Yönetici.** DISM `/ScanHealth`, `/CheckHealth` ve SFC `/verifyonly` |
| Bakım geçmişi | `-Action History -ReportPath ".\bakim-gecmisi.html"` | Son 30 günün grafiği. `-Json` saklanan en çok 50 kaydı listeler. |
| Sürücü durumu | `-Action Drivers -Json` | Ekran, ağ, ses, Bluetooth ve depolama sürücülerinin sağlayıcı, sürüm, tarih, yaş ve imza durumu. Aygıt kimliği toplanmaz. |
| Pil sağlığı | `-Action Battery -Json` | **Dizüstü.** Tasarım ve tam şarj kapasitesinden aşınma yüzdesi, döngü sayısı. %15 üstü bilgi, %30 üstü uyarı. Masaüstünde `NoBattery` döner. Seri numarası toplanmaz. |
| Bileşen deposu | `-Action ComponentStore` | **Yönetici.** DISM bileşen deposu boyutu ve bakım önerisi |
| Temizlik önizleme | `-Action CleanupPreview` | Sıkıştırmaya aday eski CBS günlükleri |
| Alan kazanımı | `-Action Cleanup` | **Yönetici.** Uygun CBS günlüklerinde yerinde NTFS sıkıştırma |
| İşlem geçmişi | `-Action Status -Json` | **Yönetici.** İşlem kimlikleri, durumlar, doğrulanan geri yükleme noktaları |
| Geri alma | `-Action Undo -Id "işlem-kimliği"` | **Yönetici.** Onayla önceki duruma dönüş |
| Kurtarma | `-Action Recover` | **Yönetici.** Yarım kalan işlemleri geri alır |

Ağ denetimi varsayılan olarak yereldir. `-ProbeGateway` yalnızca uygun yerel ağ geçitlerine ölçüm gönderir. Ağ ayarları, başlangıç durumu ve hizmetler operatör kontrolünde kalır. Program RAM önbelleğini boşaltmak yerine bellek baskısını ve gerçek kullanımı ölçer.

Disk değerlendirmesi, fiziksel ortamı birimle güvenle eşleyebildiğinde SSD/NVMe için ReTrim uygunluğunu, HDD için analiz uygunluğunu raporlar. Menüdeki **Windows ayarları** seçeneği Sürücüleri İyileştir, Depolama, Ağ, Başlangıç, Grafik ve Kurtarma ekranlarını açar.

[Başlangıç uygulamaları](https://learn.microsoft.com/en-us/windows/win32/w8cookbook/startup-apps) · [Bellek sayaçları](https://learn.microsoft.com/en-us/windows/win32/api/psapi/nf-psapi-getperformanceinfo) · [GPU sayaçları](https://devblogs.microsoft.com/directx/gpus-in-the-task-manager/) · [Optimize-Volume](https://learn.microsoft.com/en-us/powershell/module/storage/optimize-volume) · [Defrag](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/defrag) · [Windows Ayarları bağlantıları](https://learn.microsoft.com/en-us/windows/apps/develop/launch/launch-settings-app)

## Derin tanı

- **Güvenlik.** Defender'ın çalışma modu, gerçek zamanlı koruma ve imza durumu raporlanır. Güvenlik duvarı için etkin ilke deposu sorgulanır. Windows Update kaynağı yalnızca güncelleme yükleme veya kaldırmadan kaynaklanan yeniden başlatma gereğini bildirir. Erişilemeyen sinyaller açıkça işaretlenir. [Defender durumu](https://learn.microsoft.com/en-us/powershell/module/defender/get-mpcomputerstatus) · [Güvenlik duvarı profilleri](https://learn.microsoft.com/en-us/powershell/module/netsecurity/get-netfirewallprofile) · [Windows Update Agent](https://learn.microsoft.com/en-us/windows/win32/api/wuapi/nn-wuapi-isysteminformation)
- **Kararlılık.** Son 1–30 gün için WHEA, disk G/Ç, depolama zaman aşımı, NTFS, kesintili kapanma ve mavi ekran sinyalleri aranır. Her sinyal en fazla 400 olayla sınırlıdır. Rapor sayımı, son olay zamanını ve günlüğün saklama kapsamını gösterir. Olay iletileri ve ham veriler toplanmaz. [WHEA olay sorguları](https://learn.microsoft.com/en-us/windows-hardware/drivers/whea/querying-the-system-event-log-for-hardware-error-events) · [Kernel-Power 41](https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/event-id-41-restart) · [Depolama hata olayları](https://learn.microsoft.com/en-us/troubleshoot/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors)
- **Depolama.** Aygıt sunuyorsa sıcaklık, çalışma süresi, bildirilen aşınma ve hata sayaçları gösterilir. BitLocker koruma ve dönüşüm durumları ile geri yükleme noktalarının sayısı ve son zamanı raporlanır. Seri numaraları, kurtarma anahtarları ve geri yükleme açıklamaları rapora alınmaz. [Güvenilirlik sayaçları](https://learn.microsoft.com/en-us/windows-hardware/drivers/storage/msft-storagereliabilitycounter) · [BitLocker](https://learn.microsoft.com/en-us/windows/win32/secprov/getprotectionstatus-win32-encryptablevolume) · [Sistem Geri Yükleme](https://learn.microsoft.com/en-us/windows/win32/sr/systemrestore)
- **Süreç ölçümü.** `-ProcessId` için Görev Yöneticisi'ndeki PID'yi kullanın. Örnekleme 5–300 saniye, `-SampleMilliseconds` aralığı 500–5000 ms'dir. `-IncludeIo` ve `-IncludeGpu` en az 1000 ms örnek aralığı ister. Windows süreç G/Ç sayaçları dosya dışı G/Ç'yi de içerebilir. İlgili GPU örneğinin bulunmaması, ölçülmüş sıfırdan ayrılır. Süreç kimliği değişirse ölçüm kesilir. Komut satırı, hesap adı ve çalıştırılabilir dosya yolu toplanmaz. [Süreç sayaçları](https://learn.microsoft.com/en-us/dotnet/api/system.diagnostics.process?view=netframework-4.8.1) · [Win32_Process](https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32-process)

## Oyun performansı

`Gaming` komutu grafik uyumluluğunu, güç planını, sayfalama dosyasını, süreç ve disk yükünü, DPC/ISR CPU süresini ve kararlılık olaylarını okur. HAGS etkinliği Windows 11 24H2 ve sonrasında WDDM'den sorgulanır. Daha eski sistemlerde Windows grafik ayarları ve varsa kayıtlı tercih gösterilir. DXGI, ekran çıkışı için MPO desteğini, PresentMon ise yakalanan karelerin sunum modunu gösterir. Direct3D varsayılan adaptörde sınanır. Vulkan fiziksel aygıt sorgusu ve Direct3D shader cache yeteneği standart oturumda ölçülür. [WDDM özellik sorguları](https://learn.microsoft.com/en-us/windows-hardware/drivers/display/querying-wddm-feature-support-and-enablement) · [MPO sorgusu](https://learn.microsoft.com/en-us/windows/win32/api/dxgi1_3/nf-dxgi1_3-idxgioutput2-supportsoverlays) · [Direct3D shader cache yetenekleri](https://learn.microsoft.com/en-us/windows/win32/api/d3d12/ne-d3d12-d3d12_shader_cache_support_flags)

ACPI sıcaklıkları termal bölge verisi olarak gösterilir. CPU paket sensörü erişilemiyorsa alan boş kalır. Uygun NVIDIA sürücüsü sıcaklık, VRAM, grafik ve bellek frekansı, güç tüketimi ve sınır nedenlerini raporlar. Firmware hız kısıtlaması ayrı bir olaydır. [NVIDIA SMI](https://docs.nvidia.com/deploy/nvidia-smi/index.html) · [Microsoft işlemci firmware sınırı](https://learn.microsoft.com/en-us/troubleshoot/windows-server/deployment/event-id-37-windows-kernel-processor-power)

`DxgiTearingSupported` pencere modunda VRR için gerekli DXGI yeteneğini gösterir. Etkin monitörün VRR durumu için Windows Gelişmiş Ekran'a, NVIDIA kartlarda ReBAR durumu için NVIDIA Denetim Masası → Sistem Bilgileri'ne bakın. Game Mode için kayıtlı kullanıcı tercihi, MPO için çıkış yeteneği ve oyun kaydındaki sunum modu raporlanır. [Microsoft DXGI ve VRR](https://learn.microsoft.com/en-us/windows/win32/direct3ddxgi/variable-refresh-rate-displays) · [NVIDIA ReBAR doğrulaması](https://www.nvidia.com/en-us/geforce/news/geforce-rtx-30-series-resizable-bar-support/)

```cmd
pcfixer.cmd -Action Gaming -Json
pcfixer.cmd -Action Targets -Path "oyun.csv"
pcfixer.cmd -Action Frames -Path "oyun.csv" -Application "oyun.exe"
pcfixer.cmd -Action Compare -Manifest "ab.json" -Json
```

[DirectX profilleme rehberi](https://learn.microsoft.com/en-us/windows/win32/direct2d/profiling-directx-applications) · [PresentMon CSV sütunları](https://github.com/GameTechDev/PresentMon/blob/main/README-ConsoleApplication.md)

### Ekran yenileme hızı

```cmd
pcfixer.cmd -Action DisplayRefresh -Json
pcfixer.cmd -Action DisplayRefresh -ApplyDisplayRefresh
pcfixer.cmd -Action DisplayRefresh -UndoDisplayRefresh
```

İlk komut ekranların etkin yenileme hızını ve aynı çözünürlükte Windows'un sınayabildiği en yüksek hızı gösterir. İkinci komut veya ayrıntılı CMD menüsündeki **29** birincil ekranda uygun modu geçici dener. PCFixer, sürücünün bağlı monitörle uyumlu olarak sunduğu modları kullanır ve masaüstü çözünürlüğüyle etkin sinyal çözünürlüğünü kontrol eder. [Windows ekran modu sorgusu](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-enumdisplaysettingsexw) · [Windows ekran modu doğrulaması](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-changedisplaysettingsexw)

Görüntü düzgünse **K** ile kaydedin. **Esc**, **0**, CMD'nin kapanması veya 15 saniyelik sürenin dolması önceki modu geri yükler. Klonlanan ekranlarda, uzak oturumlarda ve etkin Dinamik Yenileme Hızı (DRR) yapılandırmasında işlem tanıyla sınırlıdır. Değişken Yenileme Hızı (VRR), G-SYNC ve FreeSync tercihleri korunur. Windows'un etkin modda bildirdiği VRR desteğini **Ayarlar → Sistem → Ekran → Gelişmiş ekran** bölümünde görebilirsiniz. [Microsoft ekran yenileme ve VRR rehberi](https://support.microsoft.com/en-gb/windows/hardware/display-graphics/change-the-refresh-rate-on-your-monitor-in-windows)

Kaydedilmiş bir denemeyi aynı Windows hesabında `-UndoDisplayRefresh` komutuyla veya **29** menüsünde **G** ile geri alabilirsiniz. PCFixer ekran bağlantısını, çözünürlüğü ve kayıtlı ayarı doğrular. Ayarlar dışarıdan değişmişse kaydı saklar. Bir geri alma kaydı etkinken sonraki ekran denemesi bekler.

Komutla başlatılan `AutoMaintenance` işlemi ekran tanısını varsayılan olarak önizler. Denemeyi açıkça başlatmak için `-ApplyDisplayRefresh` ekleyin.

### Aynı zaman çizelgesinde FPS ve kaynak ölçümü

Standart CMD'de çalışan oyunun PID'sini ve PresentMon konsol uygulamasının tam yolunu verin. `-DurationSeconds` kare kaydı süresidir. `-CaptureDelaySeconds` oyuna dönmek için varsayılan 5 saniyeyi değiştirir. PresentMon için Windows ETW izni gerekir.

```cmd
pcfixer.cmd -Action GameBenchmark -ProcessId 1234 -PresentMonPath "C:\Araclar\PresentMon.exe" -DurationSeconds 30 -Path "C:\FPS\before-1.csv" -ReportPath "C:\FPS\before-1.json"
```

Her tekrarda yeni dosya adları kullanın. Çoklu swap chain durumunda saklanan CSV'yi `Targets` ile inceleyin ve sonraki kayda `-SwapChain` ekleyin. Mevcut ayrı pencere akışı da kullanılabilir.

1. Oyunu açın ve Görev Yöneticisi'nden işlem kimliğini alın. Var olmayan bir CSV ve JSON yolu seçin.
2. İlk CMD penceresinde PCFixer'ı başlatın. Sayaçların başladığı mesajını gördüğünüzde ikinci pencerede PresentMon kaydını başlatın ve oyun rotasını çalıştırın.
3. CSV tamamlandıktan sonra PCFixer aynı süreç ve swap chain için kare zamanlarını yerel QPC ile Windows sayaçlarına eşler. Çoklu swap chain varsa `Targets` ile hedefi belirleyip sonraki ölçümde `-SwapChain` kullanın. A/B karşılaştırmada PCFixer, her CSV'nin hedefini eşleşen GameBenchmark JSON raporundan seçer. Oyun yeniden başlatıldığında değişen PID veya swap chain için bildirimi düzenlemek gerekmez.

```cmd
pcfixer.cmd -Action GameBenchmark -ProcessId 1234 -DurationSeconds 45 -Path "C:\FPS\before-1.csv" -ReportPath "C:\FPS\before-1.json"
PresentMon.exe --process_id 1234 --v1_metrics --qpc_time --timed 30 --terminate_after_timed --output_file "C:\FPS\before-1.csv"
```

Kare kaydı bütünüyle sayaç penceresine sığmalı ve en az iki tam sayaç örneği içermelidir. 45 saniyelik sayaç penceresi, 30 saniyelik kare kaydının başlatılması için pay bırakır. Uzun karelerin çevresindeki sayaçlar olası darboğazları incelemek içindir. Yükün görüldüğü zamanın bir kareyle çakışması, tek başına kök neden göstermez. JSON raporu mevcut dosyanın üzerine yazmaz. [PresentMon kayıt seçenekleri](https://github.com/GameTechDev/PresentMon/blob/main/README-ConsoleApplication.md#command-line-options)

WPA'nın DPC/ISR görünümünden tekil olayları dışa aktarın. İncelemek için UTF-8 CSV sütunlarını `Type,Module,DurationMs` olarak adlandırın ve süreyi noktalı milisaniye biçiminde verin. `pcfixer.cmd -Action Gaming -DpcPath "wpa.csv" -Json` komutu sürücü ve olay türüne göre toplam süre, P95 ve en uzun süreyi verir. [WPA DPC ve ISR analizi](https://learn.microsoft.com/en-us/windows-hardware/test/wpt/cpu-analysis)

Kök neden için aynı takılmayı ayrı bir izleme koşusunda yeniden üretin. Yönetici CMD'sinde Windows Performance Recorder ile kısa bir ETW kaydı alıp WPA'da inceleyin. Böylece izleme maliyeti A/B performans kabul koşusundan ayrı kalır. [Microsoft WPR profilleri](https://learn.microsoft.com/en-us/windows-hardware/test/wpt/built-in-recording-profiles)

```cmd
wpr -start GeneralProfile -start CPU -start DiskIO -start FileIO -start GPU -start Power -filemode
wpr -stop "C:\FPS\takilma.etl"
```

| Bulguyu sınamak için | WPA'da inceleyin |
| --- | --- |
| Zamanlama ve arka plan yükü | Oyunun iş parçacığı için `CPU Usage (Precise)` içindeki bekleme, hazır bekleme ve onu uyandıran iş parçacığı. Yakın zamanda çalışan süreçleri ve ilgili Görev Zamanlayıcısı olaylarını aynı pencerede karşılaştırın. |
| DPC/ISR ve sürücü | `DPC/ISR Timeline by Module, Function` içindeki zaman ve modülü, oyunun beklediği çekirdekle karşılaştırın. |
| Asset streaming ve sayfalama | Dosya yolunu `File I/O`, fiziksel beklemeyi `Disk Usage` ve süreç sayfalarını `Hard Faults` ile eşleyin. |
| Shader derlemesi | Oyun veya motorun derleme işaretlerini ya da CPU çağrı yığınlarını kontrol edin. İlk ve ısınmış tekrarları ayrı değerlendirin. |
| GPU ve frekans | GPU kuyrukları, saatler, güç ve sıcaklık örneklerini takılma çevresinde karşılaştırın. |

PCFixer uzun kare yanında bir sayaç örneğinin çakıştığını veya daha önce alındığını gösterir. Sayaçlar inceleme penceresini daraltır. Kesin neden için ilgili ETW, oyun işareti veya sürücü verisini eşleyin. [WPA grafik ve tablo listesi](https://learn.microsoft.com/en-us/windows-hardware/test/wpt/list-of-wpa-graphs)

Oyun içi zaman işaretlerinden ölçülen açılış ve yükleme sürelerini veya haricî donanım ölçerinden alınan fare, klavye ve kontrolcü gecikmelerini `GameBenchmark -MeasurementsPath "ek-olcum.json"` ile ekleyebilirsiniz. Türler `GameLaunch`, `LevelLoad`, `MouseLatency`, `KeyboardLatency` ve `ControllerLatency` değerleridir. Her tür için 2–200 örnek gerekir. Aynı tür ve yöntemi her tekrarda kullanın.

```json
{"Measurements":[{"Kind":"LevelLoad","Method":"Oyun içi yükleme başlangıç ve bitiş işaretleri","SamplesMs":[960,1014]}]}
```

### Ölçüm kuralları

- `Presented` sunum aralıklarını, `Displayed` ekrandaki kare aralıklarını, `CpuFrame` CPU kare aralıklarını ölçer. Varsayılan `Presented`'dir. Birden fazla uygulama, süreç veya swap chain varsa önce `Targets` ile hedefi bulun, sonra `Frames` için `-Application`, `-ProcessId` veya `-SwapChain` verin.
- Nötr CSV başlıkları `Application,ProcessID,SwapChainAddress,PresentedFrameTimeMs` alanlarını kullanır. Diğer ölçütler `DisplayedFrameTimeMs` ve `CpuFrameTimeMs` sütunlarından okunur. Ondalık ayırıcı nokta, birim milisaniyedir. PresentMon zaman doğrulaması `TimeInSeconds`, `TimeInMs` veya aynı bilgisayarda kaydedilen `TimeInQPC` kullanır.
- Ortalama FPS, geçerli aralık sayısının toplam saniyeye bölümüdür. %1 ve %0,1 Low FPS, sırasıyla en yavaş yüzde 1 ve yüzde 0,1'lik bölümlerin ortalama kare süresinin FPS karşılığıdır. %0,1 Low FPS ve P99,9 için en az 1.000 aralık gerekir.
- Kare akıcılığı için ardışık kare süreleri arasındaki mutlak farkın P95'i, 50 ve 100 ms üzerindeki karelerin dakika başına oranı ve `Dropped` sütunu sağlanıyorsa ekrana ulaşmayan sunumların yüzdesi raporlanır. Göreli takılma eşiği, medyanın iki katı ile medyan artı 4 ms arasındaki büyük değerdir.
- Click-to-photon ve all-input-to-photon gecikmesi yalnızca kayıtta bu ölçümler varsa gösterilir. Grup karşılaştırmasında her kayıtta eşleşen sütun ve en az 20 geçerli giriş örneği gerekir. Medyan veya p95 giriş gecikmesi 1 ms ile yüzde 5 eşiğinin büyüğünü aşarsa FPS iyileşmesi kalıcı plan için yeterli sayılmaz.
- PresentMon kaydında varsa sunumdan GPU işinin tamamlanmasına ve ekrana sunulmasına kadar geçen süreler ayrı gösterilir. Aynı gecikme karşılaştırma eşiği bu ölçümlere de uygulanır.
- Aynı oyun sürümü, rota, grafik ayarları, çözünürlük, donanım, sürücü, sıcaklık koşulları ve kayıt aracı kullanın. Önce ve sonra için en az üç bağımsız tekrar alın. Her kayıt en az 1000 kare aralığı içermeli ve 30 saniye veya daha uzun planlanan süreye yüzde 5 içinde uymalıdır.
- **Karar ölçütü:** En zayıf yeni sonuç, en iyi eski sonuca göre bir FPS ölçütünde en az yüzde 3 iyileşmeli veya P99/P99,9 kare süresini en az yüzde 10 ve 1 ms düşürmelidir. Temel FPS ve kare süresi ölçütlerinde gerileme toleransı yüzde 0,5'tir. Grup medyanında kare süresi değişkenliği, takılma oranı ve düşen kareler de değerlendirilir.

### Örnek `ab.json`

Değerleri kendi ölçümlerinize göre doldurun. `Compare` yolları çalışma klasörüne göre çözer. Canlı güç denemesinde tüm yollar tam yol olmalıdır.

```json
{
  "Application": "oyun.exe",
  "Format": "PresentMon",
  "Metric": "Presented",
  "BeforePath": ["C:\\FPS\\before-1.csv", "C:\\FPS\\before-2.csv", "C:\\FPS\\before-3.csv"],
  "AfterPath": ["C:\\FPS\\after-1.csv", "C:\\FPS\\after-2.csv", "C:\\FPS\\after-3.csv"],
  "BeforeTelemetryPath": ["C:\\FPS\\before-1.json", "C:\\FPS\\before-2.json", "C:\\FPS\\before-3.json"],
  "AfterTelemetryPath": ["C:\\FPS\\after-1.json", "C:\\FPS\\after-2.json", "C:\\FPS\\after-3.json"],
  "BeforeContext": {
    "Scenario": "Dahili benchmark, aynı rota",
    "GraphicsSettings": "1920x1080, High, VSync kapalı",
    "Hardware": "Bu bilgisayarın CPU ve GPU modeli",
    "Driver": "Gerçek GPU sürüm numarası",
    "WindowsBuild": "26300",
    "GameVersion": "Kurulu oyun sürümü",
    "CaptureTool": "Kullanılan kayıt aracı ve sürümü",
    "BenchmarkDurationSeconds": 30
  },
  "AfterContext": {
    "Scenario": "Dahili benchmark, aynı rota",
    "GraphicsSettings": "1920x1080, High, VSync kapalı",
    "Hardware": "Bu bilgisayarın CPU ve GPU modeli",
    "Driver": "Gerçek GPU sürüm numarası",
    "WindowsBuild": "26300",
    "GameVersion": "Kurulu oyun sürümü",
    "CaptureTool": "Kullanılan kayıt aracı ve sürümü",
    "BenchmarkDurationSeconds": 30
  }
}
```

### Güç planı denemesi

```cmd
pcfixer.cmd -Action PowerTrial -Manifest "ab.json"
```

Desteklenen priz gücündeki masaüstü veya iş istasyonunda **Güç Tasarrufu ya da Yüksek Performans → Dengeli** geçişini sınar.

1. Üç başlangıç CSV'si ve eşleşen üç GameBenchmark JSON raporunu mevcut plan etkin durumdayken hazırlayın. Kare karşılaştırması için `Compare` komutunda telemetri alanları isteğe bağlıdır.
2. Sonraki kayıtların klasörlerini hazırlayın. Aday CSV ve JSON dosyaları deneme başladıktan sonra oluşturulmalıdır.
3. Üç yeni oyun benchmarkını süreli pencerede sırayla alın. CSV ve JSON dosyalarının yazımı tamamlandığında Enter'a basın.

CSV başına sınır 32 MiB'dir. PCFixer işlem günlüğüne özgün planı kaydeder, geri yükleme noktası oluşturur ve daha sonra planı değiştirir. Kare dosyası karmasını, kayıt başlangıcı ve sonundaki güç planını ve CPU, GPU, RAM ile disk sayaçlarının eşleşmesini doğrular. Aday tekrarların QPC zaman aralıkları etkin deneme içinde kalmalı ve birbirine binmemelidir. Oyun, rota ve grafik ayarlarının eşleşmesi operatör beyanına dayanır. `-ReportPath "sonuc.json"` tamamlanan A/B değerlendirmesini ayrı bir rapora kaydeder.

Ölçüm eşiği geçilirse **K** tuşu geçişi korur. **0** ve **Esc** ile iptal edilebilir. Zaman aşımı, priz gücü kaybı, ölçülen gerileme veya doğrulama hatası planı geri alır. PCFixer işlemi zorla sonlandırılırsa, kesilen denemeyi yönetici CMD'de `pcfixer.cmd -Action Recover` ile geri alın. `pcfixer.cmd -Action AutoMaintenance -Manifest "ab.json"` aynı denemeyi bakım sonuna ekler.

[Powercfg komutları](https://learn.microsoft.com/en-us/windows-hardware/design/device-experiences/powercfg-command-line-options) · [PresentMon kayıt seçenekleri](https://github.com/GameTechDev/PresentMon/blob/main/README-ConsoleApplication.md#command-line-options)

## Güvenlik modeli ve kurtarma

PCFixer'ın sistem ayarlarına erişen yalnızca **iki yazma yolu** vardır: güç planı seçimi ve onaylanmış CBS günlüğü sıkıştırması. Defender, Güvenlik Duvarı, Windows Update ve kritik hizmetlere yazılmaz. DISM/SFC onarımı, fiziksel disk optimizasyonu ve genel önbellek silme işlem düzeyinde geri alma sağlanamadığı için otomasyonda yoktur. Bütünlük hatası bulunursa [Windows'un resmî onarım akışını](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/repair-a-windows-image?view=windows-11) izleyin.

- **Geri yükleme noktası.** Değişiklikten önce yeni bir nokta oluşturulur ve kimliği doğrulanır. Windows PowerShell 5.1 istemcide günde bir nokta oluşturulabilir. Sistem Koruması kapalıysa ya da nokta doğrulanamıyorsa değişiklik başlamaz.
- **Güç planı ve CBS önceliği.** Otomatik bakımda `-Manifest` kullanıldığında güç planı denemesi, geri yükleme noktası için öncelik alır. CBS günlüklerinin adayları önizlenir ve sıkıştırma ayrı bakıma kalır.
- **Güncelleme bekleyen sistem.** Windows Update yeniden başlatma gerektiriyorsa yeni değişiklik ertelenir. Yarım kalan PCFixer işleminin geri alınması bu koşuldan bağımsızdır.
- **İşlem günlüğü.** Şemaya göre doğrulanan kayıt, `%ProgramData%\PCFixer` altında yalnızca yönetici ve SYSTEM erişimli NTFS depoda tutulur. Değişiklikten önce özgün durum (güç planı kimliği veya sıkıştırma durumu ve dosya kimliği) diske yazılır. Hatalar geri almayı tetikler. Program sonlandırılırsa sonraki yönetici bakımı yarım işlemi kurtarmayı dener. Dışarıdan değiştirilen durumun üstüne yazılması engellenir. [Yeniden ayrıştırma noktaları](https://learn.microsoft.com/en-us/windows/win32/fileio/reparse-points)
- **Kaldırılan günlükler.** Windows sıkıştırılmış eski bir günlüğü sonradan kaldırırsa geri alma kaydı dosyayı `RetiredStepIndices` alanında işaretler. Dosya yeniden oluşturulmaz, sonraki işlemler engellenmez. Aynı adla duran ama kimliği değişen dosya çakışma sayılır.
- **Temizlik kapsamı.** 30 günden eski, 1–256 MiB aralığında, sabit NTFS diskteki döndürülmüş `CbsPersist_*.log` dosyalarıyla sınırlıdır. Erişim izinleri ve dosya kimliği açık dosya üzerinden doğrulanır. Aktif günlük, arşiv CAB dosyaları, kişisel veriler, kullanıcı önbellekleri ve uygulama verileri kapsam dışıdır. Dosya silinmez. Yeterli alan kazanılmazsa özgün sıkıştırma durumu geri gelir. Geri almada dosyanın genişlemesi için boş alan gerekir. [CBS günlükleri](https://learn.microsoft.com/en-us/windows/deployment/update/windows-update-logs) · [NTFS sıkıştırma](https://learn.microsoft.com/en-us/windows/win32/api/winioctl/ni-winioctl-fsctl_set_compression)

## Doğrulama ve testler

```cmd
pcfixer.cmd -Action Verify -Json
```

`Passed`: tüm test ve canlı denetimler geçti. `Partial`: testler geçti, bazı canlı sağlayıcılar eksik veri verdi. `Failed`: test veya rapor hatası, çıkış kodu 1. Alt işlemler zaman sınırıyla çalışır, testler geçici çalışma alanı kullanır. Başarısız alt işlemin hata mesajı varsa `Detail` alanında en fazla 2000 karakteri gösterilir. Rapor yalnızca komutun çalıştığı Windows sürümünü doğrular.

Test dosyalarını tek tek çalıştırmak için (Windows PowerShell 5.1):

```cmd
for %f in (Tests\*.Tests.ps1) do powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "%f"
```

Her test dosyası geçince bir "passed" satırı yazar ve 0 ile çıkar. Kapsam: değerlendirme, sağlık, depolama, performans, süreç izleme, işlem günlüğü, sürücü, rapor dışa aktarma, PDF rapor, otomatik bakım, bütünleşme (CMD, JSON, CSV, NTFS) ve doğrulama.

## Bilinen sınırlar

- Windows 11 Pro derleme 26300'de gerçek CMD başlatıcısı, donanım ve depolama tanısı, CPU/bellek/disk/GPU sayaçları ve süreç zaman serisi doğrulandı.
- Standart kullanıcıyla birleşik denetim Defender, güvenlik duvarı, Windows Update, olay günlüğü ve iki fiziksel disk verisi aldı. BitLocker ve Sistem Geri Yükleme sağlayıcıları o oturumda erişilemedi.
- Windows 11 Pro derleme 26300'de yönetici CMD ile DISM `/ScanHealth`, DISM `/CheckHealth` ve SFC `/verifyonly` sıfır çıkış koduyla tamamlandı. Ana menüde **1** ile başlatılan bakım **0** ile güvenli sınırda durdu.
- Bu yönetici oturumunda Windows, `chkdsk.exe` başlatılırken hem PCFixer içinde hem de doğrudan çalıştırmada `Erişim engellendi` döndürdü. Canlı disk denetiminin sonucu bu oturumda alınamadı.
- Hata ve kurtarma testleri sentetik değişiklikler kullanır. NTFS testi geçici dosyada gerçek sıkıştırma ve geri açmayı sınar.
- Gerçek CBS sıkıştırması, Windows 10 ve canlı A/B oyun kazanımı doğrulama kapsamı dışında kaldı.

## Lisans

[MIT](LICENSE)
