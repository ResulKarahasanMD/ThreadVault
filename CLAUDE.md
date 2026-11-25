# CLAUDE.md — ThreadVault

## Ne bu
macOS 27.0.1+ / Swift 6 (strict concurrency, `.v6` language mode) konuşma arşivi uygulaması. Katmanlı SwiftPM paketi + XcodeGen ile üretilen bir Mac app kabuğu.

| Hedef | İş |
|---|---|
| `ThreadVaultDomain` | Saf model, bağımlılıksız |
| `ThreadVaultStorage` | GRDB 7.11.1 (SQLite) |
| `ThreadVaultSearch` | GRDB üstünde arama |
| `ThreadVaultCrypto` | Şifreleme |
| `ThreadVaultImport` / `Adapters` | Dışarıdan içe aktarma |
| `ThreadVaultProcess`, `ThreadVaultUI` | İşlem yönetimi, SwiftUI |
| `threadvault` | CLI (swift-argument-parser 1.8.2) |
| `Apps/ThreadVaultMac` | XcodeGen'den üretilen macOS app |

Durum ve devir notları: `docs/BUILD_STATE.md`, `docs/HANDOFF.md`, kararlar `docs/adr/`.

## Komutlar
```bash
make check     # build + test + app  — faz geçiş kapısı
make build     # swift build
make test      # swift test
```

## Dikkat
- **Xcode çalışıyor, `make check` yeşil** (2026-10-01: Xcode 27.0 / 27A266a, Swift 6.4, `xcodegen` 2.46.0). 141 Swift Testing testi 12 koşuda geçti, 0 hata; XCTest satırlarındaki "Executed 0 tests" normal, çünkü testler Swift Testing ile yazılmış. Toplam süre ~44 sn, app `.build/DerivedData/Build/Products/Debug/ThreadVault.app` konumuna imzasız (`CODE_SIGNING_ALLOWED=NO`) derleniyor. Eski "Xcode bozuk" notu geçersiz. `xcodebuild` "unable to load libxcrun" derse önce `lipo -archs /Applications/Xcode.app/Contents/Developer/usr/lib/libxcrun.dylib` ile denetle (`x86_64 arm64 arm64e` olmalı).
- `Apps/ThreadVaultMac/ThreadVaultMac.xcodeproj` **üretilmiş** — elle düzenleme, `xcodegen generate` ile yeniden üret. **`make app` (dolayısıyla `make check`) önce `xcodegen generate` çalıştırır ve `.xcodeproj` içindeki commit'lenmemiş değişikliklerin üzerine yazar.** Kaynak her zaman `Apps/ThreadVaultMac/project.yml`.
- Bağımlılıklar `exact:` ile pinlenmiş (GRDB, ArgumentParser). Sürüm yükseltme ayrı bir karardır, sessizce yapma.
- Swift 6 strict concurrency açık: paylaşılan durum actor içinde, DTO'lar `Sendable`, view model'ler `@MainActor`. `@unchecked Sendable` ile susturma.
- `main` dalı aktif. İzinsiz commit/push yok.
- 1.7 GB (`.build` dahil; bunun 793 MB'ı `make app`'in `.build/DerivedData`'sı, 2026-09-30). Disk daralırsa `swift package clean` ve `rm -rf .build/DerivedData`. `make clean` kullanma: izlenen `.xcodeproj`'yi de siler.
