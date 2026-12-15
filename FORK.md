# FORK.md — 本 fork 的本机约定（先读这份，再读 AGENTS.md 其余部分）

这是用户自己的 fork（origin = github.com/zzeek1/cicada，upstream = github.com/wquguru/cicada），本机 Mac（Apple silicon）上的知了就是从这里编译安装的，官方 DMG 版已删除。用户只提需求，下面的流程由 AI 负责执行，不要让用户自己敲命令。用中文回复。

## 改完代码后安装到本机

- 安装会退出知了：先确认用户没在开会（知了没在记录），否则脚本会因为知了弹出「正在记录会议」确认框而停止、不安装；不要替用户点确认。
- 一条命令：`scripts/install-local.sh`（`RELEASE=1` 编译 → 退出正在运行的知了 → 旧版移进废纸篓 → 装到 `/Applications/Cicada.app` → 启动）。
- 必须用 `RELEASE=1`：保持 bundle id `com.wquguru.cicada` 和数据目录 `~/Library/Application Support/LiveSubs`（用户真实会议记录、key、词表都在这里）。不带 `RELEASE=1` 的 dev 版用 `LiveSubs Dev`，看不到用户数据，只在需要隔离试验时用 `scripts/build.sh` + `open build/Cicada.app`。
- 本机是 ad hoc 签名（无 Apple 开发者证书）。重装后若麦克风/屏幕录音/语音识别失效，让用户去 系统设置 › 隐私与安全性 删掉 Cicada 旧条目重新授权。
- 不要碰 `~/Library/Application Support/LiveSubs` 里的数据；删除一律 `trash`。

## 跟进官方更新

- App 内的「更新」会装回官方版、覆盖本地改动：提醒用户不要点；升级走 git：`git fetch upstream && git merge upstream/main`，解决冲突后 `scripts/install-local.sh`。
- 本 fork 的改动尽量放在新文件或小范围修改里，降低与 upstream 的冲突。

## Git

- 提交/推送前先问用户；推送目标是 `origin`（用户的 fork），永远不向 upstream 提 PR，除非用户明确要求。
