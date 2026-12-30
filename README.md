# auto-rust 安装说明书 — RustDesk 卡密服务器傻瓜式部署

在一台**全新服务器**（Ubuntu 22.04 / 24.04 或 Debian 12）上，两步装好
RustDesk 卡密服务器最终正常版：

- 镜像 `wecker166/rustdesk-server-card:v1.1.1`（单容器）
- 内含：ID 服务器、主中继 21117（不限速）、限速中继 21127、卡密后台、Web Client
- 后台走 HTTPS（Let's Encrypt 证书 + 自动续期）
- 默认管理员 **admin / admin**（装好立刻改密码）

仓库文件：

| 文件 | 用途 |
|---|---|
| `rustdesk-dockge.yaml` | 第一步在 Dockge 部署用的 compose |
| `Automate-rustdesk.sh` | 第二步 SSH 自动配置脚本（检查 + 补齐 + 验收） |
| `README.md` | 本说明书 |

---

## 0. 前提（脚本代替不了，先做完）

1. **域名已解析**：A 记录指向服务器公网 IP。用 Cloudflare 的必须**灰云（仅 DNS）**，橙云代理会让直连端口和证书申请都出问题。
2. **云安全组放行**：`80`、`443`、`21115`、`21116`（TCP+UDP）、`21117`、`21127`。
3. 服务器能 SSH 登录，有 root 或 sudo。
4. 已装 Docker + Dockge 最好；没装 Dockge 也行，第二步脚本会自己补容器。

> 只输入公网 IP 也能跑，但 IP 申请不了域名证书，只能配 HTTP 反代，
> 不算完整正常版（Web Client 需要 HTTPS）。要完整版必须用已解析的域名。

---

## 1. 第一步：Dockge 部署容器

1. 打开本仓库的 `rustdesk-dockge.yaml`。
2. 把里面所有 `example.com` 换成你的域名（**共 5 处**，一处都不能漏）。
3. 数据目录默认 `/home/ubuntu/Mydocker/rustdesk/server` 和
   `/home/ubuntu/Mydocker/rustdesk/api`，服务器上没有 ubuntu 用户的，
   改成你自己的目录（如 `/opt/rustdesk/server`、`/opt/rustdesk/api`）。
4. 在 Dockge 新建堆栈，名字 `rustdesk`，粘贴改好的全文，点部署。
5. 等容器状态变成运行中（首次拉镜像要几分钟）。

这一步装好的定版配置（不要改）：

- 镜像锁 `v1.1.1`，容器名 `rustdesk`，`restart: unless-stopped`，内存上限 768M
- 公网端口：21115、21116（TCP+UDP）、21117、21127
- 只绑本机 `127.0.0.1`：21114、21118、21119、21129（后台和 WebSocket 入口，
  靠 nginx 反代出去，**不要对公网放行**；21114 外网连不上是正常的）
- `MUST_LOGIN=Y`（必须登录账号才能连接）、`ENCRYPTED_ONLY=1`
- 限速：`SINGLE_BANDWIDTH=10`、`TOTAL_BANDWIDTH=200`、`LIMIT_SPEED=3`、
  `DOWNGRADE_START_CHECK=900`、`DOWNGRADE_THRESHOLD=0.5`

---

## 2. 第二步：SSH 跑自动配置脚本

SSH 登录服务器，执行：

```bash
curl -fsSL https://raw.githubusercontent.com/wk178/auto-rust/main/Automate-rustdesk.sh -o Automate-rustdesk.sh
sudo bash Automate-rustdesk.sh
```

脚本先让你**输入域名（或公网 IP）**，然后自动检查、差什么补什么：

1. 基础工具（curl 等），缺了就装
2. Docker：没有就装
3. rustdesk 容器：
   - 不存在 → 找 Dockge 的 compose 启动；找不到就自动生成
     `/opt/rustdesk/compose.yaml` 并启动
   - 配置与定版不一致（环境变量、端口绑定）→ 备份原 compose 后按定版
     修正并重建，**数据目录保留不动**
4. 域名解析是否指向本机公网 IP
5. ufw 放行端口；检测面板的 `DOCKER-USER` 拦截并提醒
6. 装 nginx + certbot，写反代并申请 Let's Encrypt 证书、启用自动续期：
   - `/` → `127.0.0.1:21114`（后台）
   - `/ws/id` → `127.0.0.1:21118`
   - `/ws/relay` → `127.0.0.1:21119`（主中继网页入口）
   - `/ws/low-relay` → `127.0.0.1:21114`（限速中继网页入口）
   - 同域名已有旧 nginx 站点：反代正确就保留，不正确就备份停用再写新配置
7. 逐项验收并打印结果：API 版本、后台 200、Web Client 200、
   两个中继 WebSocket 101、直连端口监听

脚本**可重复运行**（幂等）：哪一项失败，按提示处理后重跑即可，
已装好的不会重装、不会覆盖数据。

可选参数：

```bash
sudo bash Automate-rustdesk.sh --domain 你的域名            # 跳过输入
sudo bash Automate-rustdesk.sh --domain 你的域名 --check-only  # 只检查不修改
sudo bash Automate-rustdesk.sh --email 你的邮箱             # 证书通知邮箱
sudo bash Automate-rustdesk.sh --yes                       # 跳过确认提示
```

---

## 3. 快捷命令 `rust`

脚本首次运行会自动安装快捷命令 **`/usr/local/bin/rust`**，
并在 `/usr/local/lib/auto-rust/` 存一份本地副本。

以后 SSH 里敲：

```bash
rust              # 重新拉 GitHub 最新版脚本运行（断网时跑本地副本）
rust --check-only # 只检查
```

不用再记那串 curl 命令。

---

## 4. 脚本跑完后，手动做这 5 件

脚本管不了的，必须自己做：

1. **云安全组**再确认一遍放行：`80/443/21115/21116(TCP+UDP)/21117/21127`
2. 打开 `https://你的域名/_admin/`，用 **admin / admin** 登录，**立刻改密码**
   （这是公开默认值，不改等于后台裸奔）
3. 后台「兑换中心」改成你自己的文案与下载链接；
   「收款码」换成你自己的微信/支付宝码
   （镜像种子里是原作者的文案和收款码，不换客户会扫到别人的码）
4. **真实连接验收**：生成一张测试卡注册账号，客户端登录后主动连接一台
   互联网上的被控端，确认一次接通；再用 Web Client 连一次。
   页面能打开、端口通，都不算验收通过，必须真连上
5. **备份**：把数据目录（server + api 两个）打包下载一份到自己电脑

---

## 5. 铁律（改配置前先看）

- 限速网页入口只能叫 **`/ws/low-relay`**。写成 `/ws/relay-low` 会被
  nginx 的 `/ws/relay` 前缀吞掉，落错中继，网页连接永远超时
- 21114/21118/21119/21129 只绑 `127.0.0.1`，不要对公网放行；
  21114 外网不通是预期，不要当故障查
- 装了 KPanel 类面板的，rustdesk 容器要改「**允许外部访问**」，
  否则直连端口在 Docker 转发层被拦死，云安全组全放行也没用。
  新建/重建容器后可能再次被屏蔽，要逐个改
- **全新部署会生成新密钥对**：旧定制客户端里写死的旧公钥对不上，
  作控制端主动连接会报 `Signature mismatch`，须换新 Key 版客户端。
  迁移现行生产不要全新装，应在启动前整包复制旧机 server + api
  两个数据目录过来，密钥、账号、卡密、收款码全保留，客户端不用改
- 不要部署 v1.1.2（已作废，禁用按钮太极端）；现行定版就是 v1.1.1
- 限速版客户端须装在**被控端**且走中继才限速；打洞直连不走中继，
  不限速是预期

---

## 6. 常见问题

**后台打不开？**
先看脚本验收哪项失败。域名没解析到本机、Cloudflare 没灰云、
安全组没放 80/443、证书没申请下来，是最常见的四种。

**客户端连不上 / 一直转圈？**
查安全组 21115/21116/21117/21127 是否放行（21116 要 TCP+UDP 都放）；
装了面板的查容器是不是「允许外部访问」；账号是否登录、是否到期。

**报 Signature mismatch？**
客户端 Key 和服务器对不上。全新部署是新密钥对，换新 Key 版客户端；
官方版手填服务器时必须同时填服务器公钥。

**脚本中途失败？**
看它打印的失败项，按提示处理（多半是解析/安全组），然后敲 `rust` 重跑。
重跑不会弄坏已装好的部分。

---

## 7. 说明

- 本套装只含 RustDesk 卡密服务器。发卡站（Dujiao-Next）、V免签、
  易支付网关是独立系统，不在本镜像和本脚本范围内。
- 脚本做过语法检查和干跑验证；第一次在全新服务器实跑时，
  把输出截图留好，有失败项对照第 6 节排查，或敲 `rust` 重跑。
