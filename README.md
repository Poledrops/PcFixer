# PCFixer V1.3.6 SÜRÜMÜ HAZIR!

<img src="assets/pcfixer-logo.png" alt="PCFixer logosu" width="176" height="176">

Windows 10 ve 11 için Türkçe sistem bakım ve tanı aracı.

<img src="assets/ai-banner.svg" alt="Yapay Zekâ ile Tanı: sorununu Türkçe anlat, PCFixer ölçsün" width="100%">

## Yapay Zekâ ile Tanı

Hangi menüye bakacağını bilmene gerek yok. **“Bilgisayar durduk yere kapanıyor”** yazman yeterli.

PCFixer, cümleni anlamak için TÜBİTAK BİLGEM'in Türkçe öncelikli **Bilge-embedding-1B** modelini kullanır. Model sohbet etmez: yazdığının *anlamını* çıkarır ve doğru ölçümü seçer. Teşhisi uydurmaz, bulguları bilgisayarındaki ölçümlerden alır.

| Sen böyle yazarsın | PCFixer buna bakar |
|---|---|
| “Oyunlarım kasmaya başladı” | **Oyun takılması** · kare süreleri ve kaynak kullanımı |
| “Bilgisayar kafasına göre restart atıyor” | **Beklenmedik kapanma** · Windows olay kayıtları |
| “Güç tuşuna basıyorum, beş dakikada anca açılıyor” | **Yavaş açılış** · açılış süreleri ve başlangıç uygulamaları |
| “SSD'm neredeyse tamamen doldu” | **Disk doluluğu** · boş alan ve en büyük klasörler |

### Neden farklı?

- 🔒 **Cümlen bilgisayarından çıkmaz.** Model yerelde, ağ erişimi kapalı çalışır.
- 📏 **Tahmin değil, ölçüm.** Kanıt yetmiyorsa sonuç açıkça **“Belirsiz”** yazar.
- ❓ **Emin değilse sorar.** Tek bir açıklayıcı soru, o kadar.
- 🕘 **Hafızası var.** Benzer eski raporları bulur ve neyin değiştiğini gösterir.
- 🛡️ **Dokunmaz.** Ölçümler salt okunurdur.

### İlk kurulum

1. [bilge.gov.tr/acik-modellerimiz](https://www.bilge.gov.tr/acik-modellerimiz/) sayfasında **Bilge-embedding-1B** için **Modeli İndir** düğmesine bas.
2. Ad soyad ve e-postanı yaz, koşulları onayla ve e-postana gelen kodu gir.
3. Dosyayı İndirilenler klasörüne indir.
4. PCFixer'da **4 > 5** seç. Model bulununca onaylamak için **E** yaz.

Gerisi otomatik. 64 bit Windows, en az 8 GB bellek ve yaklaşık 15 GB boş disk alanı gerekir. Takip soruları sormak istersen yerelde çalışan bir Ollama sohbet modeli de kullanılabilir (isteğe bağlı).

<sub>**Bilge ile geliştirilmiştir** · [Built with Bilge](https://bilge.gov.tr/license) · PCFixer bağımsız bir projedir; TÜBİTAK veya TÜBİTAK BİLGEM tarafından onaylanmış ya da desteklenen bir ürün değildir.</sub>

## Neler yapar?

- Windows, disk, sürücü ve pil sağlığını kontrol eder. Yönetici yetkisiyle DISM, SFC ve CHKDSK denetimlerini çalıştırır.
- Yavaş açılışı, disk doluluğunu, beklenmedik kapanmaları ve oyun takılmalarını inceler.
- Oyun Modu, arka plan kaydı, pencereli oyun iyileştirmeleri, güç modu, RAM hızı ve bellek bütünlüğünü okur. Bu ayarları değiştirmez, ölçerek denemeniz için gösterir.
- Yönetici oturumunda Windows'un ölçtüğü, açılışı geciktiren uygulama, sürücü ve hizmetleri listeler.
- PresentMon ile FPS ve kare sürelerini ölçer. Ekran yenileme hızını ve güç planını geri alınabilir şekilde dener.
- Uygun eski Windows bakım günlüklerini sıkıştırır. PDF, HTML ve JSON raporu oluşturur ve bakım geçmişini saklar.

## Başlat

`pcfixer.cmd` dosyasını aç. Windows PowerShell 5.1 yeterli, kurulum gerekmez.

**1** Otomatik bakım · **4** Sorunumu bul · **0** Güvenli durdurma veya çıkış

[Ayrıntılı kullanım kılavuzu](https://github.com/Poledrops/PcFixer/blob/ad9b9afabfa58baa6c7ef4cda52dde608a8a8182/README.md) · [MIT lisansı](LICENSE)
