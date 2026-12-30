#!/bin/bash
# 只在这台 Mac 首次构建时运行。复用钥匙串中的专用身份，不覆盖已有证书。
set +x
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin
name="FoldBar Local Code Signing"
existing="$(security find-certificate -a -c "$name" -Z)"
if [[ -n "$existing" ]]; then
    echo "钥匙串中已有 ${name}，跳过创建。"
    exit 0
fi

# 私钥只以加密形式暂存。一次性口令经管道传递，不出现在命令参数里。
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
cd "$temp"
pass="$(openssl rand -hex 32)"
printf '%s\n' "$pass" | openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 \
    -subj "/CN=$name" -addext 'basicConstraints=critical,CA:false' \
    -addext 'keyUsage=critical,digitalSignature' -addext 'extendedKeyUsage=critical,codeSigning' \
    -keyout key.pem -out cert.pem -passout stdin
printf '%s\n%s\n' "$pass" "$pass" | openssl pkcs12 -export -name "$name" \
    -inkey key.pem -in cert.pem -out identity.p12 -passin stdin -passout stdin

# -x 禁止导出私钥。只为系统 codesign 预授权，不添加系统或用户信任例外。
printf 'import identity.p12 -f pkcs12 -P %s -x -T /usr/bin/codesign\n' "$pass" | security -i >/dev/null 2>&1
unset pass
fingerprint="$(openssl x509 -in cert.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)"
if ! security find-identity -p codesigning | grep -F "$fingerprint" >/dev/null; then
    echo "未能在当前钥匙串找到新建的签名身份，请检查默认钥匙串是否已解锁。" >&2
    exit 1
fi
echo "已创建 ${name}。后续升级直接运行 ./build.sh。"
