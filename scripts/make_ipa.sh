#!/bin/bash
# IPAStore 一键打包脚本 (macOS 专用)
#
# 作用: 按 iOS 设备 SDK 构建 Release 版本 (免签名、免开发者账号),
#       打包成 iDroid 可安装的 IPA, 并在打包前自检产物架构,
#       防止把模拟器构建误打包成 IPA (模拟器产物在 iDroid 中启动即闪退)。
#
# 用法:
#   cd IPAStore
#   ./scripts/make_ipa.sh
#
# 产物: 当前目录下的 IPAStore.ipa

set -euo pipefail

PROJECT_NAME="IPAStore"
APP_NAME="${PROJECT_NAME}.app"
BUILD_DIR="build"

echo "==> [1/4] 构建设备版 Release (generic/platform=iOS, 免签名)"

xcodebuild -project "${PROJECT_NAME}.xcodeproj" \
           -scheme "${PROJECT_NAME}" \
           -configuration Release \
           -destination 'generic/platform=iOS' \
           -derivedDataPath "${BUILD_DIR}" \
           ASSETCATALOG_COMPILER_APPICON_NAME=ipastore \
           CODE_SIGNING_ALLOWED=NO \
           CODE_SIGNING_REQUIRED=NO \
           build

APP_PATH="${BUILD_DIR}/Build/Products/Release-iphoneos/${APP_NAME}"
if [ ! -d "${APP_PATH}" ]; then
    echo "错误: 未找到构建产物 ${APP_PATH}" >&2
    exit 1
fi

BIN_PATH="${APP_PATH}/${PROJECT_NAME}"
echo "==> [2/4] 自检构建产物架构"

if ! command -v otool >/dev/null 2>&1; then
    echo "警告: 未找到 otool, 跳过架构自检" >&2
else
    # LC_BUILD_VERSION 的 platform 字段: 2 = iOS (正确), 7 = iOSSimulator (错误)
    PLATFORM=$(otool -l "${BIN_PATH}" \
        | awk '/LC_BUILD_VERSION/{found=1} found && / platform /{print $2; exit}')
    case "${PLATFORM:-unknown}" in
        2)
            echo "    平台检查通过: platform = iOS (2)"
            ;;
        7)
            echo "错误: 产物是 iOS Simulator 构建 (platform = 7), 不能安装到 iDroid。" >&2
            echo "      请确认没有手动改过 -destination 参数, 再重新运行本脚本。" >&2
            exit 1
            ;;
        *)
            echo "错误: 产物平台无法识别 (platform = ${PLATFORM:-unknown}), 不建议安装到 iDroid。" >&2
            exit 1
            ;;
    esac

    # 用 lipo 检查 arm64 切片 (otool 输出是表格式, 不适合 grep)
    if command -v lipo >/dev/null 2>&1; then
        ARCHS=$(lipo -archs "${BIN_PATH}" 2>/dev/null || true)
        case " ${ARCHS} " in
            *arm64*)
                echo "    arm64 检查通过: ${ARCHS}"
                ;;
            *)
                echo "错误: 产物中未找到 arm64 切片 (实际: ${ARCHS:-无法解析}), iDroid 只能运行 arm64。" >&2
                exit 1
                ;;
        esac
    else
        echo "警告: 未找到 lipo, 跳过 arm64 检查" >&2
    fi

    # Swift 运行库说明: 部署目标 >= iOS 12.2 时, Swift 运行库随系统固件自带
    # (在系统 dyld shared cache 内), Xcode 默认不把它打进 .app, 这与真机 App
    # 行为一致, 属正常现象。只有部署目标低于 12.2 或手动开启 ALWAYS_EMBED_
    # SWIFT_STANDARD_LIBRARIES 时才会出现 Frameworks/libswift*.dylib。
    if [ -d "${APP_PATH}/Frameworks" ]; then
        SWIFT_LIB_COUNT=$(ls "${APP_PATH}/Frameworks" 2>/dev/null | grep -c '^libswift' || true)
        echo "    内嵌 Swift 运行库: ${SWIFT_LIB_COUNT} 个 (自包含模式)"
    else
        echo "    未内嵌 Swift 运行库 (正常): 部署目标 >= iOS 12.2, 由系统固件提供"
    fi
fi

echo "==> [3/4] 打包 IPA"

STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT

# 用 ditto 复制以完整保留目录结构与文件属性
mkdir -p "${STAGE}/Payload"
ditto "${APP_PATH}" "${STAGE}/Payload/${APP_NAME}"

cd "${STAGE}"
OUTPUT_IPA="${OLDPWD}/IPAStore.ipa"
rm -f "${OUTPUT_IPA}"
zip -r -q "${OUTPUT_IPA}" Payload
cd "${OLDPWD}"

echo "==> [4/4] 完成"

IPA_SIZE=$(du -h "IPAStore.ipa" | cut -f1 | tr -d ' ')
echo ""
echo "已生成: $(pwd)/IPAStore.ipa (${IPA_SIZE})"
echo ""
echo "下一步: 把 IPAStore.ipa 传到手机, 分享给 iDroid (安装到 iOS) 完成安装。"
echo "模拟器仍然可以单独运行本项目做界面调试, 但模拟器产物不能打包给 iDroid。"
