#!/usr/bin/osascript -l JavaScript
// 几个网站能不能打开，要多久
// @command 网站
// @setting SITES text 看哪些网站？用空格隔开 default="github.com www.apple.com www.wikipedia.org"
// 系统自带的 JavaScript 就能写，输出 JSON 用 JSON.stringify，不用自己拼。
const setting = (name) => ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey(name));
const sites = setting("SITES").split(/[\s,，、]+/).filter(Boolean)
  .map((site) => [site.replace(/^https?:\/\/(www\.)?|^www\./, "").replace(/\/$/, ""), site.includes("://") ? site : `https://${site}`]);

function run() {
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  const quote = (text) => "'" + text.replace(/'/g, "'\\''") + "'";
  // 几个网站同时查，最多等 5 秒。
  const command = sites
    .map(([, url], i) => `(curl -sL -o /dev/null -m 5 -w '${i} %{http_code} %{time_total}\\n' ${quote(url)} || true) &`)
    .join(" ") + " wait";
  const answers = {};
  for (const line of app.doShellScript(command).split(/[\r\n]+/)) {
    const [index, code, seconds] = line.split(" ");
    answers[index] = { isUp: code >= 200 && code < 400, seconds: Number(seconds) };
  }
  const items = sites.map(([label], i) => {
    const answer = answers[i];
    return answer && answer.isUp
      ? { type: "status", icon: "checkmark.circle.fill", label, value: `${Math.round(answer.seconds * 1000)} 毫秒`, color: "green" }
      : { type: "status", icon: "xmark.circle.fill", label, value: "打不开", color: "red" };
  });
  return JSON.stringify({ title: "网站状态", icon: "network", refresh: 300, items });
}
