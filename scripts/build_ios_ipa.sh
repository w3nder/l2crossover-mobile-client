#!/usr/bin/env bash
# Gera o .ipa do L2 Crossover a partir do projeto Xcode exportado pelo Godot.
#
# PRE-REQUISITOS (nao da pra fugir deles):
#   - macOS com XCODE COMPLETO instalado (nao basta Command Line Tools).
#       Instale pela App Store e rode:  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
#   - Godot 4.7.2 com o export template de iOS instalado.
#
# USO:
#   ./scripts/build_ios_ipa.sh [godot_bin]
#
# Por padrao gera um .ipa SEM ASSINATURA (CODE_SIGNING_ALLOWED=NO), bom para
# sideload via AltStore / Sideloadly (eles re-assinam com sua Apple ID gratuita).
# Para assinar aqui, defina TEAM_ID=XXXXXXXXXX antes de rodar.
set -euo pipefail
cd "$(dirname "$0")/.."

GODOT="${1:-godot}"
PROJ="build/ios/l2crossover.xcodeproj"
SCHEME="l2crossover"
TEAM_ID="${TEAM_ID:-}"

# 0) checa Xcode completo
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "ERRO: xcodebuild nao encontrado. Instale o Xcode completo e rode:"
  echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
  exit 1
fi

# 1) (re)gera o projeto Xcode pelo Godot se nao existir
if [ ! -d "$PROJ" ]; then
  echo "==> Projeto Xcode ausente; exportando pelo Godot (precisa Team ID setado no preset)..."
  "$GODOT" --headless --path . --export-release "iOS" "$PROJ" || true
fi
[ -d "$PROJ" ] || { echo "ERRO: $PROJ nao foi gerado."; exit 1; }

# 2) compila o .app (device arm64)
DD="build/ios/dd"
rm -rf "$DD"
SIGN_ARGS=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="")
[ -n "$TEAM_ID" ] && SIGN_ARGS=(DEVELOPMENT_TEAM="$TEAM_ID" -allowProvisioningUpdates)

echo "==> xcodebuild (Release, iphoneos)..."
xcodebuild -project "$PROJ" -scheme "$SCHEME" -configuration Release \
  -sdk iphoneos -derivedDataPath "$DD" "${SIGN_ARGS[@]}" build

APP=$(find "$DD/Build/Products" -maxdepth 2 -name '*.app' -type d | head -1)
[ -n "$APP" ] || { echo "ERRO: .app nao encontrado apos o build."; exit 1; }

# 3) empacota em .ipa (Payload/)
echo "==> empacotando .ipa..."
rm -rf build/ios/Payload build/ios/l2crossover.ipa
mkdir -p build/ios/Payload
cp -R "$APP" build/ios/Payload/
( cd build/ios && zip -qr l2crossover.ipa Payload )
rm -rf build/ios/Payload
echo "==> PRONTO: build/ios/l2crossover.ipa"
ls -lh build/ios/l2crossover.ipa
[ -z "$TEAM_ID" ] && echo "NOTA: .ipa NAO assinado. Instale via AltStore/Sideloadly (re-assina com sua Apple ID)."
