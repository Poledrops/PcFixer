# PCFixer V1.3 SÜRÜMÜ HAZIR!

<img src="assets/pcfixer-logo.png" alt="PCFixer logosu" width="176" height="176">

Windows 10 ve 11 için Türkçe sistem bakım ve tanı aracı.

## Neler yapar?

- Windows, disk, sürücü ve pil sağlığını kontrol eder. Yönetici yetkisiyle DISM, SFC ve CHKDSK denetimlerini çalıştırır.
- Yavaş açılışı, disk doluluğunu, beklenmedik kapanmaları ve oyun takılmalarını inceler.
- Oyun Modu, arka plan kaydı, pencereli oyun iyileştirmeleri, güç modu, RAM hızı ve bellek bütünlüğünü okur. Bu ayarları değiştirmez, ölçerek denemeniz için gösterir.
- Yönetici oturumunda Windows'un ölçtüğü, açılışı geciktiren uygulama, sürücü ve hizmetleri listeler.
- **Yapay Zekâ ile Tanı** (Sorunumu bul > 5): sorununuzu Türkçe yazın, yerel Bilge-embedding-1B modeli doğru ölçümü seçsin ve eski raporlarla karşılaştırsın. İlk kullanımda birkaç GB indirir, model için TÜBİTAK sitesindeki formu bir kez doldurmanız gerekir. Sonrasında internetsiz çalışır. Takip soruları için yerelde çalışan bir Ollama sohbet modeli isteğe bağlıdır.
- PresentMon ile FPS ve kare sürelerini ölçer. Ekran yenileme hızını ve güç planını geri alınabilir şekilde dener.
- Uygun eski Windows bakım günlüklerini sıkıştırır. PDF, HTML ve JSON raporu oluşturur ve bakım geçmişini saklar.

## Yapay zekâ modelini indirme (yalnız ilk kurulum)

1. [bilge.gov.tr/acik-modellerimiz](https://www.bilge.gov.tr/acik-modellerimiz/) sayfasında **Bilge-embedding-1B** için **Modeli İndir** düğmesine basın.
2. Ad soyad ve e-postanızı yazın, koşulları onaylayın ve e-postanıza gelen kodu girin.
3. Dosyayı İndirilenler klasörüne indirin.
4. PCFixer'da **4 > 5** seçin. Model bulununca onaylamak için **E** yazın.

## Başlat

`pcfixer.cmd` dosyasını aç. Windows PowerShell 5.1 yeterli, kurulum gerekmez.

**1** Otomatik bakım · **4** Sorunumu bul · **0** Güvenli durdurma veya çıkış

[Ayrıntılı kullanım kılavuzu](https://github.com/Poledrops/PcFixer/blob/8a20cfd2c8f03b03e002c19e980a978bd1200e84/README.md) · [MIT lisansı](LICENSE)
