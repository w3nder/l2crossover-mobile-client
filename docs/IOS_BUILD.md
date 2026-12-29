# Build iOS (L2 Crossover)

O projeto exporta para iOS pelo Godot 4.7.2. O código já é cross-platform
(tem os branches `OS.get_name() == "iOS"`), e os plugins nativos Android
(`KeepAlive`, `LiveStream`) ficam **desativados no iOS por código** — ou seja,
o client roda, mas **sem o streaming de tela** (isso precisaria ser
reimplementado em Obj-C/Swift com ReplayKit).

## O preset

Existe o preset `iOS` em `export_presets.cfg`:

- `bundle_identifier = com.l2crossover.crossover`
- `version = 8`, `short_version = 0.8`
- `min_ios_version = 14.0` (o renderizador Metal do Godot exige iOS 14+)
- `targeted_device_family = 2` (iPhone + iPad)
- `app_store_team_id = ""` ← **você precisa preencher com o seu Apple Developer Team ID**
  para o Godot conseguir exportar o projeto Xcode.

## Pré-requisitos (sem fugir)

1. **macOS + Xcode COMPLETO** (Command Line Tools não basta). Depois de instalar:
   ```
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```
2. **Godot 4.7.2** com o export template de iOS instalado.
3. Uma **conta Apple** para assinar:
   - **Grátis**: roda no simulador e no seu próprio device (expira a cada 7 dias).
   - **Paga (US$99/ano)**: TestFlight / ad-hoc / App Store.

> iOS **não tem sideload livre** como o Android. Não dá pra publicar um `.ipa`
> no GitHub Releases pro público baixar e instalar direto. As opções são
> TestFlight, ad-hoc (UDIDs pré-registrados) ou App Store.

## Gerar o .ipa

### Opção A — abrir no Xcode (recomendado p/ testar no seu device)
1. Preencha `app_store_team_id` no preset **ou** deixe o Godot abrir o projeto.
2. Exporte pelo Godot (gera `build/ios/l2crossover.xcodeproj`).
3. Abra o `.xcodeproj` no Xcode, em *Signing & Capabilities* escolha o seu time
   (Apple ID grátis serve), e rode no simulador ou no seu iPhone.

### Opção B — .ipa não assinado (sideload via AltStore / Sideloadly)
Com o Xcode completo instalado:
```
./scripts/build_ios_ipa.sh /caminho/para/Godot
```
Gera `build/ios/l2crossover.ipa` **sem assinatura**. O AltStore/Sideloadly
re-assina com a sua Apple ID grátis na hora de instalar.

Para assinar no próprio build, passe o Team ID:
```
TEAM_ID=XXXXXXXXXX ./scripts/build_ios_ipa.sh /caminho/para/Godot
```

## O que já foi validado

- O export do Godot gera o projeto Xcode completo (engine `.xcframework` com
  slices de device **e** simulador, `l2crossover.pck`, storyboard, entitlements,
  `Info.plist`, MoltenVK). Só o passo final (`xcodebuild` → `.ipa`) exige o Xcode
  completo, que não estava instalado na máquina onde isto foi preparado.
- O conteúdo (packs) vem do mesmo CDN/R2 via HTTP, igual no Android.
