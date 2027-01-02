# 临时：在这台用完就扔的机器上另建一个钥匙串，密码是自己定的。预先放好令牌，写明哪几个 app 能读，就不会有没人回答的系统弹窗。
# 参数：条目 内容 app…
seed() {
  local account="$1" text="$2" list="apple-tool:,apple:" app; shift 2
  if [ ! -e "$HOME/Library/Keychains/bubble-test.keychain-db" ]; then
    security create-keychain -p test bubble-test.keychain
    security set-keychain-settings bubble-test.keychain
    security unlock-keychain -p test bubble-test.keychain
    security list-keychains -d user -s bubble-test.keychain login.keychain
    security default-keychain -d user -s bubble-test.keychain
  fi
  for app in "$@"; do list="$list,cdhash:$(codesign -dvvv "$app" 2>&1 | sed -n 's/^CDHash=//p')"; done
  security delete-generic-password -s "$SERVICE" -a "$account" >/dev/null 2>&1 || true
  security add-generic-password -A -s "$SERVICE" -a "$account" -w "$text" bubble-test.keychain
  security set-generic-password-partition-list -s "$SERVICE" -a "$account" -S "$list" -k test bubble-test.keychain >/dev/null
  echo "放好了 ${account}，能读的：${list}"
}
