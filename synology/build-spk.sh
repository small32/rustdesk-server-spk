#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
VERSION="${VERSION:-1.1.16}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
ARCHS="${ARCHS:-x86_64 armv8 armv7}"
SPK_VERSION="${VERSION}-${BUILD_NUMBER}"
CACHE="${ROOT}/synology/.cache"
DIST="${ROOT}/dist"

mkdir -p "${CACHE}/releases/${VERSION}" "${DIST}"

for arch in ${ARCHS}; do
    case "${arch}" in
        x86_64) upstream=amd64; go_arch=amd64; go_arm="" ;;
        armv8)  upstream=arm64v8; go_arch=arm64; go_arm="" ;;
        armv7)  upstream=armv7; go_arch=arm; go_arm=7 ;;
        *) echo "Unsupported architecture: ${arch}" >&2; exit 1 ;;
    esac

    zip_name="rustdesk-server-linux-${upstream}.zip"
    zip_path="${CACHE}/releases/${VERSION}/${zip_name}"
    if [ ! -f "${zip_path}" ]; then
        echo "Downloading ${zip_name} (${VERSION})..."
        curl -fL --retry 3 -o "${zip_path}.part" \
            "https://github.com/rustdesk/rustdesk-server/releases/download/${VERSION}/${zip_name}"
        mv "${zip_path}.part" "${zip_path}"
    fi

    extract_dir="${CACHE}/extract-${upstream}"
    payload_dir="${CACHE}/payload-${arch}"
    stage_dir="${CACHE}/stage-${arch}"
    for dir in "${extract_dir}" "${payload_dir}" "${stage_dir}"; do
        case "${dir}" in
            "${CACHE}/"*) rm -rf "${dir}" ;;
            *) echo "Refusing to clean unsafe path: ${dir}" >&2; exit 1 ;;
        esac
    done
    mkdir -p "${extract_dir}" "${payload_dir}/bin" "${stage_dir}/scripts" "${stage_dir}/conf" "${stage_dir}/WIZARD_UIFILES"

    python3 -c 'import zipfile, sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' \
        "${zip_path}" "${extract_dir}"

    for bin in hbbs hbbr rustdesk-utils; do
        src_bin="${extract_dir}/${upstream}/${bin}"
        [ -f "${src_bin}" ] || src_bin="${extract_dir}/${bin}"
        [ -f "${src_bin}" ] || { echo "Missing ${bin} in ${zip_name}" >&2; exit 1; }
        cp "${src_bin}" "${payload_dir}/bin/"
    done
    cp "${ROOT}/synology/spk/package/bin/supervise.sh" "${payload_dir}/bin/"
    (
        cd "${ROOT}/synology/webui"
        if [ -n "${go_arm}" ]; then
            CGO_ENABLED=0 GOOS=linux GOARCH="${go_arch}" GOARM="${go_arm}" \
                go build -trimpath -ldflags="-s -w" -o "${payload_dir}/bin/webui" .
        else
            CGO_ENABLED=0 GOOS=linux GOARCH="${go_arch}" \
                go build -trimpath -ldflags="-s -w" -o "${payload_dir}/bin/webui" .
        fi
    )
    chmod 0755 "${payload_dir}/bin/"*

    tar -czf "${stage_dir}/package.tgz" -C "${payload_dir}" bin

    cp "${ROOT}/synology/spk/scripts/"* "${stage_dir}/scripts/"
    chmod 0755 "${stage_dir}/scripts/"*
    cp "${ROOT}/synology/spk/conf/privilege" "${stage_dir}/conf/"
    cp "${ROOT}/synology/spk/WIZARD_UIFILES/"* "${stage_dir}/WIZARD_UIFILES/"
    cp "${ROOT}/synology/spk/PACKAGE_ICON.PNG" "${ROOT}/synology/spk/PACKAGE_ICON_256.PNG" "${stage_dir}/"
    cp "${ROOT}/LICENSE" "${stage_dir}/"
    sed -e "s/{{ARCH}}/${arch}/g" -e "s/{{SPK_VERSION}}/${SPK_VERSION}/g" \
        "${ROOT}/synology/spk/INFO.tpl" > "${stage_dir}/INFO"
    chmod 0644 "${stage_dir}/INFO" "${stage_dir}/LICENSE" "${stage_dir}/package.tgz" \
        "${stage_dir}/PACKAGE_ICON.PNG" "${stage_dir}/PACKAGE_ICON_256.PNG"
    chmod 0644 "${stage_dir}/conf/privilege" "${stage_dir}/WIZARD_UIFILES/"*

    output="${DIST}/rustdesk-server-${arch}-${SPK_VERSION}.spk"
    tar --format=ustar -cf "${output}" -C "${stage_dir}" \
        INFO package.tgz scripts conf WIZARD_UIFILES \
        LICENSE PACKAGE_ICON.PNG PACKAGE_ICON_256.PNG
    echo "Built ${output}"
done
