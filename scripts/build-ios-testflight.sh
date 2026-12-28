#!/usr/bin/env bash
set -euo pipefail

unset HOMEBREW_ASK
export IPHONEOS_DEPLOYMENT_TARGET="16.0"
export DIEHAO_IOS_STORE="1"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

: "${APPLE_TEAM_ID:?缺少 APPLE_TEAM_ID 环境变量}"

IOS_BUNDLE_ID="${IOS_BUNDLE_ID:-com.ldjx.accountmanager}"
IOS_BUILD_NUMBER="${IOS_BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
IOS_CODE_SIGN_IDENTITY="${IOS_CODE_SIGN_IDENTITY:-Apple Distribution}"
IOS_IPA_OUT="${IOS_IPA_OUT:-$ROOT_DIR/src-tauri/target/ios-testflight/diehao-ios-testflight.ipa}"
IOS_PROVISION_PROFILE_SPECIFIER="${IOS_PROVISION_PROFILE_SPECIFIER:-${IOS_PROVISION_PROFILE_NAME:-}}"

if [ -z "$IOS_PROVISION_PROFILE_SPECIFIER" ] && [ -n "${IOS_PROVISION_PROFILE_PATH:-}" ] && [ -f "$IOS_PROVISION_PROFILE_PATH" ]; then
  PROFILE_PLIST_TMP="$(mktemp "${TMPDIR:-/tmp}/diehao-profile-XXXXXX.plist")"
  trap 'rm -f "$PROFILE_PLIST_TMP"' EXIT
  security cms -D -i "$IOS_PROVISION_PROFILE_PATH" > "$PROFILE_PLIST_TMP"
  IOS_PROVISION_PROFILE_SPECIFIER="$(/usr/libexec/PlistBuddy -c 'Print :Name' "$PROFILE_PLIST_TMP")"
fi

if [ -z "$IOS_PROVISION_PROFILE_SPECIFIER" ]; then
  echo "缺少 IOS_PROVISION_PROFILE_SPECIFIER（或 IOS_PROVISION_PROFILE_NAME / IOS_PROVISION_PROFILE_PATH）" >&2
  exit 1
fi

echo "==> Building iOS TestFlight IPA"
echo "    Bundle ID:    $IOS_BUNDLE_ID"
echo "    Build Number: $IOS_BUILD_NUMBER"
echo "    Team ID:      $APPLE_TEAM_ID"
echo "    Profile:      $IOS_PROVISION_PROFILE_SPECIFIER"
echo "    Store Mode:   DIEHAO_IOS_STORE=$DIEHAO_IOS_STORE (mobile-sing-box stripped)"

npm run build

if [ ! -f "src-tauri/gen/apple/project.yml" ]; then
  npm run tauri -- ios init --ci --skip-targets-install
fi

if [ -d "$ROOT_DIR/src-tauri/icons/ios" ] && [ -d "$ROOT_DIR/src-tauri/gen/apple/Assets.xcassets/AppIcon.appiconset" ]; then
  cp -f "$ROOT_DIR/src-tauri/icons/ios/"*.png "$ROOT_DIR/src-tauri/gen/apple/Assets.xcassets/AppIcon.appiconset/"
fi

if [ ! -f "$ROOT_DIR/src-tauri/PrivacyInfo.xcprivacy" ]; then
  echo "未找到隐私清单: $ROOT_DIR/src-tauri/PrivacyInfo.xcprivacy" >&2
  exit 1
fi
cp -f "$ROOT_DIR/src-tauri/PrivacyInfo.xcprivacy" "$ROOT_DIR/src-tauri/gen/apple/PrivacyInfo.xcprivacy"

DIEHAO_IOS_STORE=1 cargo build \
  --manifest-path src-tauri/Cargo.toml \
  --target aarch64-apple-ios \
  --release \
  --lib \
  --features tauri/custom-protocol

LIB_SRC="$ROOT_DIR/src-tauri/target/aarch64-apple-ios/release/libmulti_agent_account_manager_lib.a"
LIB_DST_DIR="$ROOT_DIR/src-tauri/gen/apple/Externals/arm64/release"
if [ ! -f "$LIB_SRC" ]; then
  echo "未找到编译后的 iOS 静态库: $LIB_SRC" >&2
  exit 1
fi
mkdir -p "$LIB_DST_DIR"
cp -f "$LIB_SRC" "$LIB_DST_DIR/libapp.a"

python3 - \
  "$ROOT_DIR/src-tauri/gen/apple/project.yml" \
  "$ROOT_DIR/src-tauri/tauri.conf.json" \
  "$IOS_BUNDLE_ID" \
  "$IOS_BUILD_NUMBER" \
  "$APPLE_TEAM_ID" \
  "$IOS_CODE_SIGN_IDENTITY" \
  "$IOS_PROVISION_PROFILE_SPECIFIER" <<'PY'
import json
import pathlib
import re
import sys

project_path = pathlib.Path(sys.argv[1])
app_version = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))["version"]
bundle_id = sys.argv[3]
build_number = sys.argv[4]
team_id = sys.argv[5]
sign_identity = sys.argv[6]
profile_specifier = sys.argv[7]

def yaml_quote(value: str) -> str:
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'

text = project_path.read_text(encoding="utf-8")

# Version & build number (CFBundleVersion must strictly increase per version in TestFlight)
text = re.sub(
    r"(?m)^(\s*CFBundleShortVersionString:\s*).*$",
    rf'\1"{app_version}"',
    text,
)
text = re.sub(
    r"(?m)^(\s*CFBundleVersion:\s*).*$",
    rf'\1"{build_number}"',
    text,
)

# Required SDK frameworks
if "- sdk: Network.framework" not in text:
    anchor = "      - sdk: WebKit.framework\n"
    if anchor in text:
        text = text.replace(anchor, anchor + "      - sdk: Network.framework\n", 1)
if "- sdk: AVFoundation.framework" not in text:
    anchor = "      - sdk: Network.framework\n"
    if anchor in text:
        text = text.replace(anchor, anchor + "      - sdk: AVFoundation.framework\n", 1)
for sdk_dep in ("CoreFoundation.framework", "SystemConfiguration.framework", "libresolv.tbd", "Photos.framework"):
    dep_line = f"- sdk: {sdk_dep}"
    if dep_line not in text:
        anchor = "      - sdk: AVFoundation.framework\n"
        if anchor in text:
            text = text.replace(anchor, f"{anchor}      {dep_line}\n", 1)

# Product display name and Info.plist metadata
text = text.replace("      PRODUCT_NAME: 叠号\n", "      PRODUCT_NAME: AccountManager\n")
if "        CFBundleDisplayName:" not in text:
    text = text.replace(
        "        LSRequiresIPhoneOS: true\n",
        "        CFBundleDisplayName: 叠号\n        LSRequiresIPhoneOS: true\n",
        1,
    )
if "        CFBundleDevelopmentRegion:" not in text:
    text = text.replace(
        "        LSRequiresIPhoneOS: true\n",
        "        CFBundleDevelopmentRegion: zh_CN\n        LSRequiresIPhoneOS: true\n",
        1,
    )
if "        CFBundleLocalizations:" not in text:
    text = text.replace(
        "        LSRequiresIPhoneOS: true\n",
        "        CFBundleLocalizations:\n          - zh_CN\n          - en\n        LSRequiresIPhoneOS: true\n",
        1,
    )
if "        ITSAppUsesNonExemptEncryption:" not in text:
    text = text.replace(
        "        LSRequiresIPhoneOS: true\n",
        "        LSRequiresIPhoneOS: true\n        ITSAppUsesNonExemptEncryption: false\n",
        1,
    )
else:
    text = re.sub(
        r"(?m)^(\s*ITSAppUsesNonExemptEncryption:\s*).*$",
        r"\1false",
        text,
    )

for key in ("LSSupportsOpeningDocumentsInPlace", "UIFileSharingEnabled"):
    if f"        {key}:" not in text:
        anchor = "        LSRequiresIPhoneOS: true\n"
        text = text.replace(anchor, f"{anchor}        {key}: true\n", 1)

usage_descriptions = [
    (
        "NSLocalNetworkUsageDescription",
        "Used for encrypted LAN account and session sync across your devices. / 用于局域网多端加密同步账号与登录态",
    ),
    (
        "NSCameraUsageDescription",
        "Used to scan LAN sync QR codes for quick device pairing and import. / 用于扫描局域网同步二维码，快速导入账号与登录态",
    ),
    (
        "NSMicrophoneUsageDescription",
        "Used for real-time voice conversations in AI assistant pages. / 用于在 AI 助手页面中进行实时语音对话",
    ),
    (
        "NSPhotoLibraryAddUsageDescription",
        "Used to save images and media generated in chats to your Photos library. / 保存图片和媒体文件到您的系统相册",
    ),
    (
        "NSPhotoLibraryUsageDescription",
        "Used to select or save images in your Photos library. / 访问您的系统相册以保存或选择图片",
    ),
]
for key, val in usage_descriptions:
    quoted = yaml_quote(val)
    if re.search(rf"(?m)^\s*{key}:", text):
        text = re.sub(rf"(?m)^(\s*{key}:\s*).*$", rf"\1{quoted}", text)
    else:
        anchor = "        LSRequiresIPhoneOS: true\n"
        text = text.replace(anchor, f"{anchor}        {key}: {quoted}\n", 1)

if "        NSAppTransportSecurity:" not in text:
    text = text.replace(
        "        LSRequiresIPhoneOS: true\n",
        "        LSRequiresIPhoneOS: true\n        NSAppTransportSecurity:\n          NSAllowsLocalNetworking: true\n",
        1,
    )

# Modern full-screen launch screen (avoids ibtool storyboard issues)
text = text.replace("      - path: LaunchScreen.storyboard\n", "")
text = text.replace("        UILaunchStoryboardName: LaunchScreen\n", "        UILaunchScreen: {}\n")

# Guard tauri xcode-script so we reuse our pre-built DIEHAO_IOS_STORE=1 static library
old_script = "          npm run -- tauri ios xcode-script"
new_script = '          [ "${SKIP_TAURI_XCODE_SCRIPT:-0}" = "1" ] || npm run -- tauri ios xcode-script'
if new_script not in text and old_script in text:
    text = text.replace(old_script, new_script, 1)

# Keep Assets.xcassets intact (REQUIRED for Assets.car / App Store Connect ITMS validation)
# and include PrivacyInfo.xcprivacy as a bundle resource.
if "      - path: PrivacyInfo.xcprivacy\n" not in text:
    if "      - path: Assets.xcassets\n" in text:
        text = text.replace(
            "      - path: Assets.xcassets\n",
            "      - path: Assets.xcassets\n      - path: PrivacyInfo.xcprivacy\n",
            1,
        )
    else:
        raise SystemExit("project.yml 缺少 Assets.xcassets 条目，无法保证 TestFlight 图标打包为 Assets.car")

# Patch app target settings ONLY (so SwiftPM dependencies are not forced into manual signing)
lines = text.splitlines(keepends=True)
target_start = None
target_end = len(lines)
for idx, line in enumerate(lines):
    if re.match(r"^  multi-agent-account-manager_iOS:\s*$", line):
        target_start = idx
        continue
    if target_start is not None and re.match(r"^  [A-Za-z0-9_.-]+:\s*$", line):
        target_end = idx
        break

if target_start is None:
    raise SystemExit("project.yml 中未找到 target: multi-agent-account-manager_iOS")

target_lines = lines[target_start:target_end]
settings_idx = None
base_idx = None
base_end = None
for rel_idx, line in enumerate(target_lines):
    if re.match(r"^    settings:\s*$", line):
        settings_idx = rel_idx
        continue
    if settings_idx is not None and base_idx is None:
        if re.match(r"^      base:\s*$", line):
            base_idx = rel_idx
            continue
        if re.match(r"^    [A-Za-z0-9_.-]+:", line):
            break
    elif base_idx is not None and base_end is None:
        if not line.startswith("        ") and line.strip() != "":
            base_end = rel_idx
            break

if settings_idx is None or base_idx is None:
    raise SystemExit("project.yml 中 multi-agent-account-manager_iOS 缺少 settings.base 结构")
if base_end is None:
    base_end = len(target_lines)

signing_keys = {
    "PRODUCT_BUNDLE_IDENTIFIER": yaml_quote(bundle_id),
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "DEVELOPMENT_TEAM": yaml_quote(team_id),
    "CODE_SIGN_STYLE": "Manual",
    "CODE_SIGN_IDENTITY": yaml_quote(sign_identity),
    '"CODE_SIGN_IDENTITY[sdk=iphoneos*]"': yaml_quote(sign_identity),
    "PROVISIONING_PROFILE_SPECIFIER": yaml_quote(profile_specifier),
}

existing_base = target_lines[base_idx + 1 : base_end]
updated_base = []
seen = set()
for line in existing_base:
    matched_key = None
    for k in signing_keys:
        if re.match(rf"^        {re.escape(k)}:\s*", line):
            matched_key = k
            break
    if matched_key is not None:
        updated_base.append(f"        {matched_key}: {signing_keys[matched_key]}\n")
        seen.add(matched_key)
    else:
        updated_base.append(line)

for k, v in signing_keys.items():
    if k not in seen:
        updated_base.append(f"        {k}: {v}\n")

target_lines = target_lines[: base_idx + 1] + updated_base + target_lines[base_end:]
lines = lines[:target_start] + target_lines + lines[target_end:]
new_text = "".join(lines)

# Sanity assertions
for required in (
    "      - path: Assets.xcassets",
    "      - path: PrivacyInfo.xcprivacy",
    "ITSAppUsesNonExemptEncryption: false",
    f'PRODUCT_BUNDLE_IDENTIFIER: {yaml_quote(bundle_id)}',
    f'DEVELOPMENT_TEAM: {yaml_quote(team_id)}',
    "CODE_SIGN_STYLE: Manual",
    f'PROVISIONING_PROFILE_SPECIFIER: {yaml_quote(profile_specifier)}',
    f'CFBundleVersion: "{build_number}"',
    f'CFBundleShortVersionString: "{app_version}"',
):
    if required not in new_text:
        raise SystemExit(f"project.yml 校验失败，缺少预期配置: {required}")

project_path.write_text(new_text, encoding="utf-8")
print(f"Patched project.yml for TestFlight v{app_version} ({build_number}), bundle={bundle_id}")
PY

(
  cd "$ROOT_DIR/src-tauri/gen/apple"
  xcodegen generate --spec project.yml
)

OUT_DIR="$ROOT_DIR/src-tauri/target/ios-testflight"
ARCHIVE_PATH="$OUT_DIR/diehao.xcarchive"
EXPORT_DIR="$OUT_DIR/export"
EXPORT_OPTIONS_PLIST="$OUT_DIR/ExportOptions.plist"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR" "$EXPORT_DIR"

SKIP_TAURI_XCODE_SCRIPT=1 xcodebuild \
  -project "$ROOT_DIR/src-tauri/gen/apple/multi-agent-account-manager.xcodeproj" \
  -scheme "multi-agent-account-manager_iOS" \
  -configuration release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE_PATH" \
  ARCHS=arm64 \
  IPHONEOS_DEPLOYMENT_TARGET=16.0 \
  archive

python3 - "$EXPORT_OPTIONS_PLIST" "$APPLE_TEAM_ID" "$IOS_BUNDLE_ID" "$IOS_PROVISION_PROFILE_SPECIFIER" <<'PY'
import plistlib
import sys

out_path, team_id, bundle_id, profile_specifier = sys.argv[1:5]
data = {
    "method": "app-store-connect",
    "destination": "export",
    "signingStyle": "manual",
    "teamID": team_id,
    "provisioningProfiles": {
        bundle_id: profile_specifier,
    },
    "stripSwiftSymbols": True,
    "uploadSymbols": True,
    "manageAppVersionAndBuildNumber": False,
}
with open(out_path, "wb") as f:
    plistlib.dump(data, f)
PY

xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS_PLIST" \
  -exportPath "$EXPORT_DIR"

EXPORTED_IPA="$(find "$EXPORT_DIR" -maxdepth 1 -name '*.ipa' -type f -print -quit)"
if [ -z "$EXPORTED_IPA" ] || [ ! -f "$EXPORTED_IPA" ]; then
  echo "exportArchive 未生成 .ipa 文件" >&2
  exit 1
fi

mkdir -p "$(dirname "$IOS_IPA_OUT")"
cp -f "$EXPORTED_IPA" "$IOS_IPA_OUT"

python3 - "$IOS_IPA_OUT" "$ROOT_DIR/src-tauri/tauri.conf.json" "$IOS_BUNDLE_ID" "$IOS_BUILD_NUMBER" <<'PY'
import json
import pathlib
import plistlib
import sys
import zipfile

ipa_path, tauri_conf_path, expected_bundle, expected_build = sys.argv[1:5]
expected_version = json.loads(pathlib.Path(tauri_conf_path).read_text(encoding="utf-8"))["version"]

with zipfile.ZipFile(ipa_path, "r") as zf:
    names = zf.namelist()
    app_prefixes = sorted({
        n.split("/", 2)[0] + "/" + n.split("/", 2)[1] + "/"
        for n in names
        if n.startswith("Payload/") and ".app/" in n
    })
    if not app_prefixes:
        raise SystemExit("IPA 校验失败: 未找到 Payload/*.app")
    app_prefix = app_prefixes[0]

    for rel in ("Assets.car", "PrivacyInfo.xcprivacy", "embedded.mobileprovision", "Info.plist"):
        full = app_prefix + rel
        if full not in names:
            raise SystemExit(f"IPA 校验失败: 缺少 {full}")

    info = plistlib.loads(zf.read(app_prefix + "Info.plist"))
    checks = {
        "CFBundleIdentifier": (info.get("CFBundleIdentifier"), expected_bundle),
        "CFBundleShortVersionString": (info.get("CFBundleShortVersionString"), expected_version),
        "CFBundleVersion": (info.get("CFBundleVersion"), expected_build),
        "ITSAppUsesNonExemptEncryption": (info.get("ITSAppUsesNonExemptEncryption"), False),
    }
    for k, (actual, expected) in checks.items():
        if actual != expected:
            raise SystemExit(f"IPA Info.plist 校验失败: {k} 期望 {expected!r}，实际 {actual!r}")

    icon_name = info.get("CFBundleIconName") or info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName")
    print(f"Verified TestFlight IPA: {ipa_path}")
    print(f"  Bundle ID: {info.get('CFBundleIdentifier')}")
    print(f"  Version:   {info.get('CFBundleShortVersionString')} ({info.get('CFBundleVersion')})")
    print(f"  Icon Name: {icon_name or '(see Assets.car)'}")
    print("  Assets.car / PrivacyInfo.xcprivacy / embedded.mobileprovision: OK")
PY

ls -lh "$IOS_IPA_OUT"
