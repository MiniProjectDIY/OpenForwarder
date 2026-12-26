# OpenForwarder

[![Tests](https://github.com/MiniProjectDIY/OpenForwarder/actions/workflows/test.yml/badge.svg)](https://github.com/MiniProjectDIY/OpenForwarder/actions/workflows/test.yml)
[![Build](https://github.com/MiniProjectDIY/OpenForwarder/actions/workflows/build.yml/badge.svg)](https://github.com/MiniProjectDIY/OpenForwarder/actions/workflows/build.yml)

在 OpenWrt 上通过 AT 指令口读取 USB 4G/5G 模块（如移远 RM520N）的短信，在 LuCI 中查看、删除、清空，并推送到 Pushover。

*English: OpenWrt packages that read SMS from a modem's AT port, show them in LuCI and forward them to Pushover. Handles Chinese (UCS2) and long concatenated messages. Builds as a regular OpenWrt feed.*

![收件箱](docs/images/inbox.png)

## 功能

- PDU 模式读取，支持 GSM 7-bit（含扩展字符）、UCS2 中文、emoji；长短信按 8 位/16 位参考号合并，分段乱序、跨多轮到达都能拼好，超时带 `[…]` 推送，补齐后再推完整内容
- 两种存储方式：**保存到路由器并从 modem 删除**（默认，防止 SIM/模块存储写满）或 **保留在 modem 上**
- LuCI 收件箱：分页、筛选、单条/批量删除、清空、立即读取、重新推送，显示存储占用和推送状态
- 设置页：端口下拉（识别 USB 型号、接口号、占用进程）、端口测试、读取间隔、Pushover Token / User Key / 设备 / 优先级 / 提示音 / 标题模板 / 代理、测试推送
- Pushover 失败自动重试；首次启动时已有的短信默认只保存不推送；重复投递的同一条短信只显示、推送一次
- 默认开启实时模式：保持 AT 口打开监听 `+CMTI` 新短信通知（多段长短信防抖合并，300 秒兜底轮询）；检测到端口被其他程序共享或响应失步时自动关闭端口并回退到定时轮询
- 与 QModem、ModemManager 等同时使用 AT 口的程序共存：每条响应都核对归属，对不上就放弃本轮，绝不据此删除短信

## 组成

| 包 | 内容 |
|---|---|
| `smsforward` | 后台守护进程（ucode），可单独使用，通过 ubus 对象 `smsforward` 操作 |
| `luci-app-smsforward` | LuCI 界面 |
| `luci-i18n-smsforward-zh-cn` | 简体中文翻译 |

都是 `PKGARCH:=all`，所有架构通用。依赖：`ucode ucode-mod-fs ucode-mod-io ucode-mod-uci ucode-mod-ubus ucode-mod-uloop coreutils-stty uclient-fetch ca-bundle`（配置代理时另需 `curl`）。

**支持 OpenWrt 25.12 和 snapshot**（apk）。24.10 缺少 `ucode-mod-io`，不支持。

## 安装

### 作为 feed 编译（推荐）

在 OpenWrt 源码或 SDK 目录里：

```sh
cp feeds.conf.default feeds.conf      # 已有 feeds.conf 则跳过
echo "src-git openforwarder https://github.com/MiniProjectDIY/OpenForwarder.git" >> feeds.conf
./scripts/feeds update -a
./scripts/feeds install -a -p openforwarder
make menuconfig     # LuCI -> Applications -> luci-app-smsforward
make package/luci-app-smsforward/compile V=s
```

产物在 `bin/packages/<arch>/openforwarder/`，装到路由器：

```sh
apk add --allow-untrusted smsforward-*.apk luci-app-smsforward-*.apk luci-i18n-smsforward-zh-cn-*.apk
```

固定某个版本：`src-git openforwarder https://github.com/MiniProjectDIY/OpenForwarder.git;v1.2.0`。

### 用 Release 里的包

[Releases](https://github.com/MiniProjectDIY/OpenForwarder/releases) 里的包均为 `PKGARCH:=all`（不限 CPU 架构），包含：

- **`.apk`**（CI 用官方 SDK 编译，按 `master` / `openwrt-25.12` 区分）：
  ```sh
  apk add --allow-untrusted smsforward-*.apk luci-app-smsforward-*.apk luci-i18n-smsforward-zh-cn-*.apk
  ```
- **`.ipk`**（`*_all.ipk`，适用于仍使用 `opkg` 且自带 `ucode-mod-io` 的固件）：
  ```sh
  opkg install smsforward_*_all.ipk luci-app-smsforward_*_all.ipk luci-i18n-smsforward-zh-cn_*_all.ipk
  ```
- **离线安装包 `smsforward-*.tar.gz`**（不需要编译或包管理器安装本包）：
  ```sh
  tar xzf smsforward-*.tar.gz
  sh smsforward-*/install.sh            # 自动安装依赖，保留已有配置
  sh smsforward-*/install.sh uninstall  # 卸载，保留配置和已存短信
  ```

## 使用

1. LuCI → 服务 → 短信转发 → 设置
2. 选 AT 指令端口，点“立即测试”，能看到模块型号说明端口可用（移远一般有 ttyUSB2、ttyUSB3 两个 AT 口，选没有被别的程序占用的那个）
3. 勾选“启用读取”，填 Pushover 的 API Token 和 User Key，点“发送测试”
4. 保存并应用，到“收件箱”查看

![设置](docs/images/settings.png)

命令行：

```sh
ubus call smsforward status
ubus call smsforward list '{"limit":20}'
ubus call smsforward poll
logread -e smsforwardd
```

完整的 ubus 接口和 UCI 选项见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 排错

| 现象 | 处理 |
|---|---|
| `no response within 8 s (wrong AT port, or another program is reading this port?)` | 换另一个 AT 口；“测试端口”结果和收件箱状态会列出同时打开该口的进程 |
| `unexpected response (port shared with another program?)` | 有别的程序同时在用这个口，偶发无妨，频繁出现请换端口 |
| `+CMS ERROR: 302` | 模块不支持该存储（常见于 SM/ME 之一），在设置里取消勾选即可 |
| 收件箱提示“后台正在读取 modem” | 部分模块读存储很慢（RM520N 读 ME 每条约 0.7 秒），首次读取较多短信时正常 |
| 推送失败 | 失败原因显示在对应短信下方；Token / User Key 都是 30 位字母数字 |

模块相关的观察和手动测试指令见 [docs/MODEM-NOTES.md](docs/MODEM-NOTES.md)。

## 开发

```sh
git clone https://github.com/MiniProjectDIY/OpenForwarder.git
cd OpenForwarder
sh tests/run.sh all       # 单元测试 + 端到端测试（模拟 modem，无需路由器和 root）
```

需要 Linux 环境（Windows 上用 WSL2，并把仓库放在 WSL 的文件系统里，不要放在 `/mnt/c`）。

- [AGENTS.md](AGENTS.md)：给 AI 编程助手（Claude Code 等）的约定和易错点
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)：设计、数据格式、ubus 接口、配置项
- [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)：编译、测试、翻译、发布
- [CHANGELOG.md](CHANGELOG.md)

## 许可

Apache-2.0，见 [LICENSE](LICENSE)。
