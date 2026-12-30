# auto-rust — RustDesk 卡密服务器傻瓜式自动配置

全新服务器（Ubuntu 22.04/24.04 或 Debian 12）两步装好最终正常版
`wecker166/rustdesk-server-card:v1.1.1`（单容器：ID 服务器 + 主中继 21117 +
限速中继 21127 + 卡密后台 + Web Client），含 HTTPS 与证书自动续期。

## 前提（脚本代替不了）

1. 域名已解析：A 记录指向服务器公网 IP。用 Cloudflare 必须**灰云（仅 DNS）**。
2. 云安全组放行：`80/443/21115/21116(TCP+UDP)/21117/21127`。
3. 服务器已装 Docker + Dockge（没装 Dockge 也行，脚本会自己补容器）。

## 第一步：Dockge 部署

打开 `rustdesk-dockge.yaml`，把所有 `example.com` 换成你的域名（共 5 处），
在 Dockge 新建堆栈 `rustdesk`，粘贴全文，部署。

默认管理员：**admin / admin**（装好立刻登录后台改密码）。

## 第二步：SSH 跑自动配置脚本

```bash
curl -fsSL https://raw.githubusercontent.com/wk178/auto-rust/main/Automate-rustdesk.sh -o Automate-rustdesk.sh
sudo bash Automate-rustdesk.sh
```

脚本会让你输入域名（或公网 IP），然后自动：

- 检查 Docker，没有就装
- 检查 rustdesk 容器：不存在就找 compose 启动 / 自动生成启动；
  配置与定版不一致（环境变量、端口绑定）就备份原 compose 后修正重建，数据目录保留
- 检查域名解析与本机公网 IP 是否一致
- ufw 放行端口；检测面板 `DOCKER-USER` 拦截并提醒
- 装 nginx + certbot，写反代（`/`→21114、`/ws/id`→21118、`/ws/relay`→21119、
  `/ws/low-relay`→21114），申请 Let's Encrypt 证书，启用自动续期
- 逐项验收：版本、后台 200、Web Client 200、两个中继 WebSocket 101、端口监听

可重复运行（幂等）；失败项按提示处理后重跑即可。

脚本首次运行会自动安装快捷命令 `at`（`/usr/local/bin/at`）：以后 SSH 里敲
`at` 就重新拉 GitHub 最新版脚本运行，断网时跑本地副本
`/usr/local/lib/auto-rust/Automate-rustdesk.sh`。
注意这会盖住系统自带的 `at` 定时命令（`/usr/bin/at` 仍在，用全路径调用）。
只检查不修改：`sudo bash Automate-rustdesk.sh --domain 你的域名 --check-only`

> 输入公网 IP 时无法申请域名证书，只能配 HTTP 反代，不算完整正常版。
> 要 HTTPS + Web Client 正常，必须用已解析的域名。

## 脚本跑完后手动做

1. 云安全组确认放行上述端口
2. `https://你的域名/_admin/` 用 admin/admin 登录，立刻改密码
3. 后台「兑换中心」改文案与下载链接；「收款码」换成你自己的码
4. 生成测试卡注册账号，客户端登录主动连接一次，Web Client 再连一次
5. 备份数据目录（server + api）并下载一份到自己电脑

## 铁律

- 限速入口只能叫 `/ws/low-relay`，写成 `/ws/relay-low` 会被 nginx 前缀吞掉，网页连接永远超时
- 21114/21118/21119/21129 只绑 `127.0.0.1`，不要对公网放行；21114 外网不通是正常的
- 装了 KPanel 类面板的，容器要改「允许外部访问」，否则直连端口被 Docker 层拦死
- 全新部署生成新密钥对，旧定制客户端 Key 对不上（作控制端报 Signature mismatch），须换新 Key 版
