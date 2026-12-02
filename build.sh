#!/bin/bash
source common.sh
if [[ "${1-}" == "--arm64-test" ]]; then
    set -e -o pipefail
    arm64_test=1
else
    arm64_test=0
    set_keys
fi
export VERSION=$(grep -m1 -o '[0-9]\+\(\.[0-9]\+\)\{3\}' vanadium/args.gn)
export CHROMIUM_SOURCE=https://chromium.googlesource.com/chromium/src.git # https://github.com/chromium/chromium.git
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update
sudo apt-get install -y sudo lsb-release file nano git curl python3 python3-pillow imagemagick librsvg2-bin
sudo dpkg --add-architecture i386; sudo apt-get update; sudo apt-get install -y libgcc-s1:i386

git clone --depth 1 https://chromium.googlesource.com/chromium/tools/depot_tools.git
export PATH="$PWD/depot_tools:$PATH"
mkdir -p chromium/src/out/Default; cd chromium/src
git init
git remote add origin $CHROMIUM_SOURCE
git fetch --depth 1 "$CHROMIUM_SOURCE" "+refs/tags/$VERSION:refs/tags/$VERSION"
git checkout $VERSION
cp $SCRIPT_DIR/.gclient ../.gclient
if (( arm64_test )); then
    sed -i "s/'checkout_pgo_profiles': True/'checkout_pgo_profiles': False/" ../.gclient
fi

# https://grapheneos.org/build#browser-and-webview
rm -rf $SCRIPT_DIR/vanadium/patches/*trichrome-{apk-build-targets,browser-apk-targets}.patch
rm -rf $SCRIPT_DIR/vanadium/patches/*{detailed,supported}-language*.patch
rm -rf $SCRIPT_DIR/vanadium/patches/*javascript-optimizer-{site-setting,settings-UI}.patch
rm -rf $SCRIPT_DIR/vanadium/patches/*component-updates.patch
rm -rf $SCRIPT_DIR/vanadium/patches/*{pdf,PDF,for-content-public,toolbar-button,configs-from-config-app,config-app-parsing,new-tab-card,predictive-back}*.patch
# rm -rf $SCRIPT_DIR/vanadium/patches/*crashpad*.patch
replace "$SCRIPT_DIR/vanadium/patches" "VANADIUM" "TITANIUM"
replace "$SCRIPT_DIR/vanadium/patches" "Vanadium" "Titanium"
replace "$SCRIPT_DIR/vanadium/patches" "vanadium" "titanium"
git am --whitespace=nowarn --keep-non-patch $SCRIPT_DIR/vanadium/patches/*.patch

gclient sync -D --no-history --nohooks
gclient runhooks
./build/install-build-deps.sh --no-prompt

source $SCRIPT_DIR/patch.sh
cp $SCRIPT_DIR/args.gn out/Default/args.gn
if (( arm64_test )); then
    sed -i 's/^target_cpu = "arm"$/target_cpu = "arm64"/; s/^symbol_level = 1$/symbol_level = 0/; s/^generate_linker_map = true$/generate_linker_map = false/' out/Default/args.gn
    printf '\nchrome_pgo_phase = 0\nuse_thin_lto = false\n' >> out/Default/args.gn
    df -h .
    gn gen out/Default
    autoninja -C out/Default chrome_public_apk

    apk_dir="$SCRIPT_DIR/artifacts"
    mkdir -p "$apk_dir"
    export PATH="$PWD/third_party/jdk/current/bin:$PATH"
    apksigner=$(find third_party/android_sdk/public/build-tools -name apksigner | sort | tail -n 1)
    test -x "$apksigner"
    signing_dir=$(mktemp -d)
    trap 'rm -rf -- "$signing_dir"' EXIT
    export TITANIUM_APK_PASSWORD
    TITANIUM_APK_PASSWORD=$(openssl rand -hex 24)
    keytool -genkeypair -keystore "$signing_dir/titanium.p12" -storetype PKCS12 \
        -storepass:env TITANIUM_APK_PASSWORD -keypass:env TITANIUM_APK_PASSWORD \
        -alias titanium -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=Titanium Android Test"
    apk="$apk_dir/Titanium-Cookies-$VERSION-arm64-v8a.apk"
    "$apksigner" sign --ks "$signing_dir/titanium.p12" --ks-key-alias titanium \
        --ks-pass env:TITANIUM_APK_PASSWORD --out "$apk" out/Default/apks/ChromePublic.apk
    "$apksigner" verify --verbose --print-certs "$apk"
    (
        cd "$apk_dir"
        sha256sum "$(basename "$apk")" > SHA256SUMS.txt
    )
    exit 0
fi
gn gen out/Default # gn args out/Default; echo 'treat_warnings_as_errors = false' >> out/Default/args.gn
mkdir -p out/tmp out/release

autoninja -C out/Default chrome_public_apk
mv $(find out/Default/apks -name 'Chrome*.apk') out/tmp/$VERSION-armeabi-v7a.apk
sed -i 's/target_cpu = "arm"/target_cpu = "arm64"/' out/Default/args.gn
autoninja -C out/Default chrome_public_apk chrome_public_bundle
mv $(find out/Default/apks -name 'Chrome*.apk') out/tmp/$VERSION-arm64-v8a.apk
mv $(find out/Default/apks -name 'Chrome*.aab') out/tmp/$VERSION-arm64-v8a.aab

export PATH=$PWD/third_party/jdk/current/bin/:$PATH
export ANDROID_HOME=$PWD/third_party/android_sdk/public
sign_apk out/tmp/$VERSION-armeabi-v7a.apk out/release/$VERSION-armeabi-v7a.apk
sign_apk out/tmp/$VERSION-arm64-v8a.apk out/release/$VERSION-arm64-v8a.apk
sign_aab out/tmp/$VERSION-arm64-v8a.aab out/release/$VERSION-arm64-v8a.aab
rm -rf $SCRIPT_DIR/keys
