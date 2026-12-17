# 修复日志 Fix Log

本文件记录 TVBox-iOS 项目每次问题修复的过程。**每条修复必须包含**:问题现象 → 根因分析(含实证) → 代码修改(文件 + 具体改动) → 验证 → 测试步骤。

规则:每次修复问题都用本文件记录并保存在项目根目录(`/Users/yung/Documents/Coding/iOS/TVBox-iOS/FIX_LOG.md`),详细记录问题与修改过程。新条目加在文件顶部。

---

## 2026-08-14 · 192.168.1.19(fNOS)shinobi 容器 MariaDB 起不来:`Can't connect to local MySQL server through socket '/var/run/mysqld/mysqld.sock' (111)` 循环

### 问题现象

shinobi(shinobisystems/shinobi:dev,自带 MariaDB 10.3.29)容器日志无限刷
`mysqladmin: connect to server at 'localhost' failed / Can't connect to local MySQL server through socket '/var/run/mysqld/mysqld.sock' (111)`。
数据目录绑定挂载自 fNOS 存储 `/vol3/1000/TPLinkVideo/mysql`。

### 根因分析(实证)

- **容器内看到的是裸 mode bits,宿主 ACL 不生效**:fNOS(/vol3)数据目录宿主侧是 mode 000 + POSIX ACL 授权。
  但 **Docker bind mount 只透传 raw mode,ACL 跨容器命名空间不生效** —— 容器里 `ls -la` 看到 mysql 目录是
  `d?????????` / 000。实证三连:`setfacl -m u:101:x /vol3` 后容器仍 ENTER 失败;`chmod 755` 顶层目录后容器立即可
  进入(`ENTER_OK`),证明容器唯一依据就是 mode bits。
- **mysqld 以 uid 101 落权**:shinobi 容器以 root 起,但其捆绑的 `mysqld_safe --user=mysql` 把 mysqld 降到
  `mysql` 用户(容器内 uid 101 = 宿主 uid 101)。宿主 `/vol3/1000/TPLinkVideo/mysql` 是 `root:root` 无 ACL,
  uid 101 既不能穿越 /vol3 也无法打开 mode 000 的 datadir → mysqld 对 `aria_log_control` 报 Errcode 13 EACCES、
  对 `ibdata1` 报 "must be writable" → Aria/InnoDB 初始化失败 → mysqld 反复重启 → shinobi init 脚本的
  `mysqladmin` 轮询循环刷 111。
- 时序陷阱:容器重启后 socket 文件是**旧的**(时间戳 Jul 29),轮询 `ls socket` 立即"命中"会误判已就绪,
  必须等真实 mysqld 进程出现。

### 修改

数据目录改归容器 uid 101 并给标准文件权限(非 /vol3 上的代码,是 fNOS 应用数据目录):

```bash
sudo chown -R 101:101 /vol3/1000/TPLinkVideo/mysql
sudo chmod -R u+rwX,g+rX,o-rwx /vol3/1000/TPLinkVideo/mysql
```

(容器内 uid 101 = 宿主 uid 101,无需映射;`rwX` 只对目录加执行位,文件保持 rw-r-----,满足 mysqld 打开
aria_log_control / ibdata1 / ib_logfile* 的读写要求。)

### 验证

- 重启后 `ps aux` 出现真实 `/usr/sbin/mysqld --user=mysql`(非仅 mysqld_safe),CPU 高=正在 InnoDB 恢复。
- `mysqladmin ping` → **`mysqld is alive`**;socket 由 mysql 用户新生成。
- datadir 文件时间戳刷新为 Aug 14(`ibdata1`/`ib_logfile0`/`ccio`),属主 `mysql:mysql`。
- `docker logs` → `Shinobi : Web Server Listening on 8080` + **`Shinobi is ready.`**,111 循环消失。
- 启动 SQL 报一行 `ERROR 1396 ... CREATE USER failed for 'majesticflame'@'127.0.0.1'` 是建库脚本对已存在
  用户非幂等,benign,不阻断启动(Shinobi 照常 ready)。

### 测试步骤

```bash
sudo docker restart shinobi   # 等 ~60s
sudo docker exec shinobi mysqladmin ping          # 期望: mysqld is alive
sudo docker exec shinobi mysql -e "SHOW DATABASES" # 期望: ccio 等库可见
sudo docker logs shinobi --since 2m | tail         # 期望: Shinobi is ready,无 111 循环
```

### 沉淀知识(踩坑后写死的认知)

**fNOS 存储目录(/vol3)绑定挂载进 Docker 容器时,宿主的 POSIX ACL 权限不会透传**;容器进程只认 raw mode
bits。所以任何在 /vol3 上跑的容器服务,若其进程降权到非 root uid(如 mysqld→uid 101),必须在**宿主侧把目录
chown/chmod 到对应 uid**(容器 uid == 宿主 uid),不能依赖 fNOS 的 ACL。root 容器进程不受影响(绕过权限)。

---

## 2026-08-14 · 192.168.1.19(x86_64 Debian 12 真机 fNOS)部署 tvbox-worker:全链路就绪;KVM 权限自愈 / 网关空响应缓存守卫 / LAN IP Linux 探测

### 问题现象

① start-local.sh 在真机上报「模拟器进程启动后退出(约 4s)」,emulator.log 显示
`This user doesn't have permissions to use KVM (/dev/kvm)` + `x86_64 emulation currently requires hardware acceleration!`。
② 自愈 KVM 后 worker/网关全绿,但 **jar 源经网关请求返回 HTTP 200 空 body(0.007s)**,worker 直达却返回
真数据(8 分类/32KB) → iOS 端分类会一片空白。
③ start-local.sh 完成横幅显示 `LAN: http://127.0.0.1:8090`,真机取不到局域网 IP(iOS 连不上)。

### 根因分析(实证)

- **KVM 权限(实测)**:`/dev/kvm` 存在(机器支持硬件加速),但 `kvm` 组 `kvm:x:104:` 成员列表为空,
  `yung` 不在组里 → emulator 检测到 KVM 存在却无权访问,直接拒绝启动。脚本原只有「无 /dev/kvm → TCG」
  分支,没覆盖「有 KVM 但无权限」,TCG 兜底也走不到。
- **空响应被缓存(实证)**:`SpiderService.worker()` 对 worker 返回**无条件** `responseCache.put()`;worker
  首次加载 jar(下载+Init)期间返回空串/`{}`,被缓存 60s → 后续 jar 请求全部命中空缓存(0.007s 空 200)。
  `POST /api/spider/clear` 后立即恢复真数据(32,218 字节),坐实缓存污染。
- **LAN IP(代码缺陷)**:`ipconfig getifaddr` 是 macOS 命令,Linux 必然失败 → 回退 127.0.0.1。

### 代码修改

**`tvbox-worker/scripts/start-local.sh`**:
- Linux 加速检测改为三分支:① 无 /dev/kvm → TCG;② 有 KVM 但无权限 → **自动 `sudo gpasswd -a $USER kvm`
  自愈**(免密 sudo 或 `SUDO_PASS`+`sudo -A` askpass,模式同 setup-env.sh),加完提示重跑
  (组权限新登录会话才生效),实在改不了才降级 TCG。
- **LAN IP 跨平台探测**:macOS 用 `ipconfig getifaddr en0/en1`;Linux 用 `ip -4 route get` 取默认路由
  源 IP(避开 docker 172.x 网桥),再回退 `hostname -I`。

**`tvbox-worker/server/src/main/java/com/tvbox/proxy/service/ResponseCache.java`**:
- `put()` 加守卫:**空串/空白/裸 `{}`(SpiderNull 或超时占位)不缓存**。真实空结果形如
  `{"class":[],"list":[]}`,不会是空串或无字段 `{}`;不缓存让下一请求自然重试 worker。

### 验证

- 真机 192.168.1.19(fNOS x86_64 Debian 12,7.7Gi,KVM 硬件加速):setup-env.sh EXIT=0 → start-local.sh
  第一遍自动把 yung 加入 kvm 组(退出码 1),第二遍全链路绿:模拟器 KVM boot(26s)、worker /health OK、
  网关 UP、JS 源自检 12 条、jar 源经网关 homeContent 8 分类/32,218 字节。
- Mac → 真机跨机器(模拟 iOS):`http://192.168.1.19:8090/actuator/health` = UP;jar homeContent miss
  0.85s / hit 0.010s,两次响应 32,218 字节**逐字节一致**(缓存命中正常,只是不再缓存空)。
- 网关 jar 重建(`./gradlew bootJar`)+ vendor/artifacts 同步 + 真机网关重启(新 jar)后上述验证通过。
- 横幅正确显示 `LAN: http://192.168.1.19:8090`。

### 测试步骤

```
# 新 Linux 真机部署(有 KVM 但用户不在 kvm 组):
rsync -a scripts/ yung@<host>:~/tvbox-worker/scripts/
ssh <host> 'cd ~/tvbox-worker && SUDO_PASS=<pass> ./scripts/start-local.sh'   # 第一遍:自动加 kvm 组,退出码 1
ssh <host> 'cd ~/tvbox-worker && ./scripts/start-local.sh'                    # 第二遍:全链路就绪
# 验证:
curl http://<host>:8090/actuator/health
curl -XPOST http://<host>:8090/api/spider/homeContent -H 'Content-Type: application/json' \
  -d '{"jarUrl":"https://raw.liucn.cc/box/fty.jar","sourceKey":"玩偶","api":"csp_WoGG","ext":""}'
```

---

## 2026-08-14 · 192.168.1.4(ARM Ubuntu 24.04 Parallels VM)部署:Google 无 Linux arm64 模拟器 → AVD 路死;脚本加 SUDO_PASS 非交互提权 / 无模拟器分支 / TCG / 低内存自适应

### 问题现象

① 在 192.168.1.4(parallels/John2026#,ARM Ubuntu 24.04)按脚本部署:setup-env.sh 的 apt 段在
无 tty 的 SSH 下卡 sudo 密码 → 后续步骤没提权照跑 → sdkmanager 报 `JAVA_HOME is not set` 退出
(openjdk 根本没装上)。
② sudo 修好后,sdkmanager 装 5 个 SDK 组件**整批失败**:`Warning: Failed to find package 'emulator'`。
③ `start-local.sh` 在此机器找不到 emulator(报错文案还写 macOS 的 `~/Library/Android/sdk`)。

### 根因分析(实证)

- **sudo 提权(脚本 bug,实证)**:`$SUDO` 是命令前缀,**bash 不会重解析变量展开里的 `|`** —— 把
  `echo pass | sudo -S` 塞进 `$SUDO` 后,`$SUDO apt-get update` 被拆词成 `echo John2026# | sudo -S apt-get...`
  一坨 echo 参数,**apt 从未执行**(日志里那两行 `John2026# | sudo -S apt-get...` 就是 echo 的输出)。
- **emulator 缺包(架构事实,实证)**:拉 `repository2-3.xml` 查 emulator 包,host-os/arch 仅
  `linux/x64`、`macosx/x64+aarch64`、`windows/x64` → **Google 从未发布 Linux arm64 模拟器二进制**,
  sdkmanager 在 arm64 上解析不到 `emulator` 包 → 整批 5 组件一起失败。
- 机器事实:无 `/dev/kvm`(即使有模拟器也只能 TCG,极慢)、无 binder/ashmem(redroid 死路,且官方
  redroid 镜像本就只发 x86_64)、内存仅 1.9Gi、无 passwordless sudo。

### 代码修改

**`tvbox-worker/scripts/setup-env.sh`**:
- **`SUDO_PASS` 环境变量**:非交互部署(SSH 无 tty 且无 passwordless sudo)时改用 **`sudo -A` +
  `SUDO_ASKPASS` 临时脚本**提权(密码写临时 askpass 脚本,`trap ... EXIT` 删除;不塞管道变量)。
- **`EMU_OK` 判定**:Linux arm64 时跳过 `emulator`+系统镜像+AVD,只装构建组件
  (platform-tools/platforms;android-33/build-tools;33.0.1),打印可跑 worker 的路径
  (① x86_64 Linux redroid ② 真机 Mac Route A ③ 其他机器起 worker、本机只跑网关)。
- **低内存主机自适应**:物理内存 <4Gi 时把 AVD `hw.ramSize` 压到 768MB(`AVD_RAM_SIZE=` 可覆盖),
  防 OOM/狂换页。
- 汇总段在 `EMU_OK=0` 时提示 `start-local.sh` 用不了、SDK 仅供构建。

**`tvbox-worker/scripts/start-local.sh`**:
- **Linux 无 `/dev/kvm` → `-accel off` 强制 TCG** + 打印中文警告;adb 上线/boot 等待上限在 TCG 模式
  放宽(设备上线 2min→6min、boot 6min→20min)。
- **SDK 默认值**:Linux 兜底 `~/android-sdk`(非 login shell 下 `ANDROID_HOME` 可能没被 source
  .bashrc,旧逻辑会错落到 macOS 路径)。
- **找不到 emulator** 时平台感知文案 + Linux arm64 根因提示(Google 未发布该架构模拟器)。

### 验证

- 192.168.1.4:`setup-env.sh` 全绿 **EXIT=0** —— JDK17(`/usr/lib/jvm/java-17-openjdk-arm64`)+
  build-tools;33.0.1 + platforms;android-33 + platform-tools;37.0.1 装齐;AVD 明确跳过
  (⚠️ 无官方 emulator);汇总提示 start-local 不可用。
- 192.168.1.4:`start-local.sh` 干净退出 **exit 1** —— 找到 Linux SDK、报「找不到 emulator +
  Google 未发布 Linux arm64 模拟器」指引,**无挂起**。
- 开发机(真 Mac,HVF=1):`start-local.sh` 全链路零回归 —— 模拟器已有/boot 第 1 次轮询 → worker
  /health OK → 网关在跑跳过 → JS 源链路返回 8 条(虎牙直播推荐)。

### 测试步骤

1. ARM Linux 新机:`rsync -a tvbox-worker/ user@机:~/tvbox-worker/` →
   `SUDO_PASS=<密码> ./scripts/setup-env.sh` → 应跳过 emulator/AVD、只装构建组件、全绿 EXIT=0。
2. `./scripts/start-local.sh` → 应快速 exit 1 并解释无 Linux arm64 模拟器(不挂起)。
3. 真机 Mac / x86_64 Linux:重跑 setup-env + start-local,确认正常路径零回归。

---

## 2026-08-14 · 新 Mac 部署:vendor 离线包零联网全绿 + 模拟器在无嵌套虚拟化 VM 上起不来(HVF 硬编码)+ start-local 挂死修复

### 问题现象

① 全新 Mac(192.168.64.3,UTM 虚拟机)跑 `setup-env.sh`:直连 dl.google.com 被堵、
Java 走 Clash 代理时 TLS 握手被掐 → sdkmanager 永远 `Failed to download any source lists!`。
② 用户要求把整套软件打进项目文件夹,换新设备直接从文件夹本地安装、避免大文件下载失败(macOS/Linux 都要支持)。
③ 即使 setup-env 全绿后,`start-local.sh` 在模拟器崩溃时**静默挂死**:`adb wait-for-device`
永久阻塞、无任何输出,用户无从判断。

### 根因分析(实证)

- **网络**:新 Mac 直连 dl.google.com 的 TCP 被堵(connect 10s 超时、0 字节、http=000);走 Clash
  代理 curl 0.26s 拿 200,但 **Java 的 TLS 握手被 Clash 掐断**(`SSLHandshakeException: Remote host
  terminated the handshake`,HTTP CONNECT 与 SOCKS5 隧道都失败;同代理 curl 却通)→ 绕过代理直连又被堵、
  走代理 Java 挂,两难 → **联网安装是死路,vendor 离线包是唯一正解**。
- **macOS rsync 嵌套坑**:`rsync -a SRC DEST` 当 DEST 已存在且无尾斜杠时产出 `DEST/SRC`(嵌套一层)
  → build-vendor 改用 `mkdir -p + cp -R src/. dest/`。
- **模拟器 HVF 硬编码**:新 Mac 是 VM,`sysctl kern.hv_support` 无输出(exit 1)= **无嵌套虚拟化**,
  Hypervisor.framework 不可用。emulator 36.5.11 对 **arm64-on-macOS 内部硬编码 `-enable-hvf`**
  (`-verbose` 抓 qemu 命令行证实:`-machine type=virt -enable-hvf`)。六次实证:
  默认/`-accel off`/`-qemu -accel tcg`/包装 qemu 剥 `-enable-hvf` 全部崩 `HVF error:
  HV_UNSUPPORTED`(wrapper 收到的只是前端参数,`-enable-hvf` 是前端内部构造、外部 argv 够不到)。
  二进制字符串确认 TCG 已编译(`tcg_accel_class_init`)但 arm64 路径永远先走 HVF → **TCG 软模拟在这台
  机器上不可达**。根因=硬件限制(嵌套虚拟化),非脚本 bug。

### 代码修改

**`tvbox-worker/scripts/start-local.sh`** 1/5 加固(两处):
- **HVF 预检**:macOS 上 `sysctl -n kern.hv_support != 1` 时打印中文警告(根因 + 替代方案:真机 Mac /
  x86_64 Linux redroid / 宿主机给 VM 开嵌套虚拟化),不再无提示。
- **模拟器进程存活监控**:启动后轮询 `adb devices` 同时 `kill -0 $EMU_PID` 盯进程,崩溃立刻打印
  emulator.log 尾部并 `exit 1`;boot 循环加中途死亡检测;2 分钟设备未上线(进程活着)也明确报错。
  **取代原 `adb wait-for-device` 无限阻塞**。

### 验证

- 新 Mac(192.168.64.3):`setup-env.sh` 全绿 **EXIT=0、零联网**(vendor 4.1G 全组件校验通过,SDK/JDK
  全走本地)。`start-local.sh` 现打印 HVF 警告 → 模拟器崩溃 14s 内捕获 → 输出根因 + 替代方案 →
  EXIT=1,不再挂死。
- 开发机(真 Mac,HVF=1):`start-local.sh` 正常路径零回归 —— 模拟器 boot(第 5 次轮询)→ worker 安装
  拉起 → /health OK → 网关已在跑跳过 → JS 源链路返回 20 条(虎牙直播推荐)。

### 测试步骤

1. 换新设备(无网/弱网):`rsync -a tvbox-worker/ user@新机:~/tvbox-worker/` → `./scripts/setup-env.sh`
   → 全绿即 SDK/JDK 本地就位(零联网);再 `./scripts/start-local.sh`。
2. 真机 Mac:`./scripts/start-local.sh` → 正常拉起模拟器/worker/网关,全链路自检返回条目。
3. 无嵌套虚拟化的 macOS VM:`./scripts/start-local.sh` → 应看到 HVF 警告与替代方案并快速 exit 1,
   而不是挂在 wait-for-device。

---

## 2026-08-13 · setup-env.sh 在全新 Mac(组件全缺)上 sdkmanager 仍报「Failed to download any source lists」:3/6 加网络预检 + 重试 + JAVA 校验

### 问题现象

脚本放到**全新 Mac**(Homebrew/JDK/SDK 全没有)上跑,3/6 sdkmanager 依旧报
`Failed to download any source lists!`。此前开发机「全绿」验证走的是 3/6 **本地组件已齐
→ 跳过联网**路径,从未真正触发过全量下载;新 Mac 5 个组件全缺,必须真联网拉 manifest,
这才是从没被验证过的路径。

### 根因分析(实证)

- **网络路径本身没问题(开发机实测)**:带 `-Djava.net.preferIPv4Stack=true` 跑
  `sdkmanager --list` / `--install platform-tools`(指向全新空目录),远端 manifest
  `Fetch remote repository… 100% Computing updates` 拉取成功;`curl -sI` 到
  `dl.google.com/android/repository/repository2-3.xml` → HTTP 200 / 0.3s。
- **sdkmanager 的 SDK root 由自身所在目录推导,不读 `ANDROID_HOME` env**(实证:
  `ANDROID_HOME=/tmp/empty-sdk sdkmanager --list_installed` 列出的仍是真实 SDK 的包)
  → 脚本把 cmdline-tools 装进目标 `$SDK` 后 root 天然一致,这条无 bug。
- **新 Mac 上该报错只剩一种可能**:那台机到 dl.google.com 的 **JVM 通道不通**(curl 可过、
  Java 连不上,代理/区域网络典型症状)。而脚本此前只透传 sdkmanager 英文报错,不区分
  「网络问题」与「脚本问题」,用户无从下手。

### 代码修改

**`tvbox-worker/scripts/setup-env.sh`** 3/6 加固:
- 新增 `check_net()`:只在**真要联网**时(下载 cmdline-tools / 装缺失组件)用 curl 预检
  `dl.google.com`,不通直接打印中文诊断(VPN/代理/清华 TUNA 镜像 `mirrors.tuna.tsinghua.edu.cn/AndroidSDK/` 手动解压到 $SDK 后重跑),并 `exit 1`;已连通只查一次(`NET_CHECKED`)。
- cmdline-tools 下载加重试:3 次循环 + `curl --retry 3 --connect-timeout 15`,`-s` 校验产物非空。
- 跑 sdkmanager 前硬校验:`$SDKMAN` 可执行、`$JAVA_HOME_VAL/bin/java` 真实存在,防 1/6 JDK 装失败后 sdkmanager 蒙圈。

### 验证

- `bash -n` 通过;开发机快路径完整跑全绿:`✅ cmdline-tools 已就绪 / 组件检查:5 个,缺失 0 个 / ✅ 跳过联网安装`——**且未触发「预检 dl.google.com」**,确认 `check_net` 只在真要联网时跑,没破坏「已装即跳过」。

### 测试步骤

1. 全新 Mac 跑 `./scripts/setup-env.sh`:网络不通 → 3/6 直接报 `❌ 无法访问 dl.google.com` + 代理/VPN/镜像提示;通了 → 正常进入下载安装。
2. 确认新 Mac 用的是最新脚本:`grep -n NET_CHECKED tvbox-worker/scripts/setup-env.sh` 应有输出(无 = 旧拷贝,重拷)。

---

## 2026-08-13 · setup-env.sh 安装 SDK 组件失败:sdkmanager 走 IPv6 拉不到清单 + JAVA_HOME 探测到残留路径

### 问题现象

修完 brew PATH 后重跑 `setup-env.sh`,卡在 3/6:cmdline-tools 下载成功(146MB,curl 直连
dl.google.com HTTP 200),但 `sdkmanager --install` 报
`Failed to download any source lists! / IO exception while downloading manifest /
Failed to find package 'platform-tools'`,退出。

### 根因分析(实证)

- **① sdkmanager 走 IPv6**:curl 能直连(IPv4)但 Java 的 HTTPS 默认解析走 IPv6 连
  dl.google.com 超时。实证:同一时刻 `curl -sI https://dl.google.com/android/repository/repository2-3.xml`
  → 200;`sdkmanager --list_installed`(无参数)→ 网络异常;加
  `-Djava.net.preferIPv4Stack=true` → 立即正常拉到包清单、`--install platform-tools`
  100% 装完(exit=0)。
- **② `detect_java_home()` 探测出残留路径**:脚本输出 `JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-17.jdk/Contents/Home`,
  但该目录**不存在**(`ls` No such file)。实证:本机真实 JDK 17 都在**用户级**
  `~/Library/Java/JavaVirtualMachines/`(`jbr-17.0.14`、`corretto-17.0.13`),系统级
  `/Library/Java/JavaVirtualMachines/` 为空。旧 `detect_java_home` 只返回字符串、不验证
  `bin/java`,把无效路径写进 `~/.zshrc` 会让后续 gradle/sdkmanager 全炸(sdkmanager 对
  无效 JAVA_HOME 直接报 "JAVA_HOME is set to an invalid directory" 退出)。

### 代码修改

**`tvbox-worker/scripts/setup-env.sh`**:
- `detect_java_home()` 重写:全部候选**验证 `bin/java` 真实存在**,优先级 ① macOS 用户级
  JDK 目录里挑版本 17(`jbr/corretto/temurin…`)→ ② `/usr/libexec/java_home -v 17` →
  ③ `$JAVA_HOME`(验证)→ ④ Linux 路径;最后兜底验证,无效返回空。
- 探测到有效 JDK 后 **`export JAVA_HOME`**,覆盖用户 shell 里可能残留的无效值。
- 3/6 sdkmanager 调用包 `-Djava.net.preferIPv4Stack=true`(经 `JAVA_TOOL_OPTIONS`,用后
  还原/清除),`--licenses` 与 `--install` 都覆盖。

### 验证

- `bash -n` 通过;新 `detect_java_home` 实证命中 `/Users/yung/Library/Java/JavaVirtualMachines/corretto-17.0.13/Contents/Home`(bin/java 存在)。
- 修复后 sdkmanager 实装 `platform-tools` 成功(exit=0),远程仓库拉取正常。

### 补充(同问题最终形态):3/6 本地已齐仍退出

- **新发现**:sdkmanager `--install` **即使本地 5 个组件全装,也会先拉远程 manifest 确认版本**;网络不通
  (或 JVM IPv6 超时)时拉取失败 → `Failed to find package 'platform-tools'` 报错退出,尽管什么都不缺。
- **再修** `setup-env.sh` 3/6:先 `--list_installed`(只读本地,不依赖外网)判定 5 组件缺失清单,**缺的才装**;
  全齐则 `✅ 5 个组件均已安装,跳过联网安装`。`--list_installed` 与 `--install` 都包 IPv4。
- **终验**(整机实测):完整跑 `setup-env.sh` 全绿 —— 1/6 打印有效 corretto、3/6 跳过联网、4/6 AVD
  `Pixel_9_Pro_API_35` 已存在跳过、5/6 local.properties、6/6 `~/.zshrc` L167 写入有效 JAVA_HOME。

### 测试步骤

1. 重跑 `./scripts/setup-env.sh`:3/6 应打印 `组件检查:5 个,缺失 0 个` + `✅ …跳过联网安装`,不再报清单失败。
2. 6/6 后 `cat ~/.zshrc` 确认 `export JAVA_HOME=` 指向**真实存在**的 JDK 17 路径(本机 = corretto-17.0.13)。

---

## 2026-08-13 · setup-env.sh 装 Homebrew 后误报「Homebrew 安装失败」

### 问题现象

新 Mac 跑 `./scripts/setup-env.sh`:Homebrew 实际安装成功(日志 "Installation successful!"、`/opt/homebrew/bin/brew` 已生成),但脚本打印 `❌ Homebrew 安装失败` 退出,后续 JDK/adb/SDK 全部没装。

### 根因分析(实证)

- 脚本校验装没装上用的是 `command -v brew`,而 **Homebrew 安装脚本只把 `eval "$(/opt/homebrew/bin/brew shellenv)"` 写进 `~/.zprofile`**,当前 shell(安装前已启动、非 login shell)的 PATH 不会自动出现 `/opt/homebrew/bin`(Apple Silicon)。所以 brew 已装好,但 `command -v brew` 依旧查不到 → 误报失败退出。
- 实证:安装输出末尾 "Next steps: Run these commands in your terminal to add Homebrew to your PATH … eval …" —— Homebrew 自己都要求手动补 PATH;装完 `ls /opt/homebrew/bin/brew` 存在,但同进程 `command -v brew` 为空。

### 代码修改

**`tvbox-worker/scripts/setup-env.sh`**:
- 新增 `find_brew()`:先 `command -v`,再轮询 `/opt/homebrew/bin/brew`(Apple Silicon)/`/usr/local/bin/brew`(Intel)/`/home/linuxbrew/.linuxbrew/bin/brew` 绝对路径;
- 判定改 `[ -z "$(find_brew)" ]`,安装命令失败才报错;装完再验一次绝对路径;
- 已装但不在 PATH → 当场 `export PATH="$(dirname "$BREW"):$PATH"`,保证脚本后续 `install_pkg` 的 `brew install` 可用。

### 验证

- `bash -n scripts/setup-env.sh` 通过;本机 `/opt/homebrew/bin/brew` 存在,`find_brew` 逻辑命中。
- 重跑脚本应跳过安装、直接进入 JDK/adb/SDK 安装(当前终端若已 `source ~/.zprofile` 则更直接)。

### 测试步骤

1. 重跑 `./scripts/setup-env.sh`(brew 已装)→ 不应再报「Homebrew 安装失败」,应从 1/6 JDK 17 继续。
2. 全新 Mac:直接跑脚本 → brew 装完自动补 PATH,后续步骤连续完成。

---

## 2026-08-13 · macOS 部署 worker 流程/脚本核对:README API 章节补齐 authData/authPoll/cardUi

### 问题现象

「更新 macOS 部署 worker 的流程与脚本(如有修改)」。逐项核对 `tvbox-worker/scripts/*.sh`、
根 `README.md`、`server/README.md` 与 worker/网关实际代码,发现:**部署脚本与代码已完全对齐,无需改动**;
但两个 README 的 API 端点清单落后于 worker/网关演进,漏记了新增的云盘授权/功能卡端点。

### 根因分析(实证)

- **脚本(无漂移,逐条对照代码实证)**:
  - `start-local.sh` 用 `am start-foreground-service -n com.tvbox.worker/.WorkerService` —— `WorkerService` 是前台服务(`startForeground`+`START_STICKY`,源码实证),Android 14+ 必须这样拉,正确;
  - `/health` 返回纯文本 `OK`(RemoteServer L218),脚本 `grep -qi 'ok'` 大小写不敏感匹配,正确;
  - 网关 `/actuator/health` 存在(`server/build.gradle` 有 `spring-boot-starter-actuator`,默认暴露),脚本 grep `"UP"`,正确;
  - `TVBOX_WORKER_URL=http://localhost:$WORKER_PORT`(L134)覆盖配置默认 `http://android-worker:9090`(docker compose 服务名)—— 与 memory「本机重启必须带该 env,否则 jar 源全返回 {}」一致;
  - `adb forward tcp:9090`、AVD `Pixel_9_Pro_API_35`、SDK 组件(platform-33/build-tools-33.0.1)对齐 AGP 7.4.2 / compileSdk 33。
- **README 漂移**:
  - 网关 `SpiderController` 已转发 `POST /api/spider/authData`(L127)、`authPoll`(L137),`SpiderService.authData/authPoll` 原样转发 worker(`WorkerClient.call`);worker `RemoteServer` 有 `authData`/`authPoll` 分发块(L578-596);
  - worker `/proxy` 有 `do=cardUi`(L247/355,契约 `{type:clear|sort|qr|unknown}`)、`do=clearCookie`(L270)、`do=panSortData`(L308)、`do=input`(L397);
  - 但根 `README.md` API 章节、`server/README.md` API 章节都只列到 `playerContent`,漏 authData/authPoll/cardUi。

### 代码修改

**`tvbox-worker/README.md`** API 章节:端点列表加 `authData,authPoll`;新增两行说明(授权闭环 + `GET /proxy?do=cardUi` 契约)。

**`tvbox-worker/server/README.md`**:
- 方法清单加 `POST /api/spider/authData`、`POST /api/spider/authPoll`(含 body 字段与超时对齐说明);
- 「拉流反代」下新增 `do=` 特殊 handler 表:`cardUi`/`clearCookie`/`panSortData`/`input`。

**`tvbox-worker/scripts/*.sh`**:**未改动**(已与代码一致)。

### 验证

- 逐条对照源码核实(见根因分析实证行号);
- 改后两处 README 格式无破损(code fence/表格闭合)。

### 测试步骤

1. `cat tvbox-worker/server/README.md` → API 章节可见 authData/authPoll 与 do= 表。
2. `cat tvbox-worker/README.md` → API 章节端点列表含 authData,authPoll 与 cardUi 说明。
3. (可选)跑 `./scripts/start-local.sh` 全链路自检,确认脚本本身行为无回归(未改脚本)。

---

## 2026-08-13 · 点播播放器剩余时长(总时长)标签截断:小时格式显示不完整

### 问题现象

详情页点播播放器底部控制条右侧剩余时长显示不全,如「-2:43…」带省略号,总时长(小时格式 `-2:45:28`)只露出分钟位。

### 根因分析(实证)

- 长片剩余时长走小时格式,`formatTime` 输出如 `-2:45:28`(8 字符,≈50pt@11pt 等宽数字字体)。
- `layoutControls()` 里 `elapsedLabel`/`remainingLabel` 固定宽 **48pt**,小时格式文本溢出 → UILabel 尾部补省略号「…」(OCR 读作 `-2:43：..`)。
- 实证:奥德赛(2026) 火狐 hhm3u8 流,旧版截图右侧显示 `-2:43…` 被截;新版显示完整 `-2:45:28`。

### 代码修改

**`TVBox/ViewControllers/VodPlayerViewController.swift`** `layoutControls()`:
- `elapsedLabel` 宽 48→64(x 保持 12)
- `remainingLabel` 宽 48→64(x `width-60`→`width-76`)
- `progressSlider` x 62→80、宽 `width-124`→`width-160`(随标签加宽自动让位,仍左右对称)
- 直播播放器未改:其 landscape remaining 已 62pt、portrait 已 70pt,均容纳小时格式。

### 验证

构建装机后播放奥德赛(2026) 火狐 hhm3u8:控制条显示 `00:06` / `-2:45:28` 完整无省略号;暂停按钮生效(时间冻结 00:37 持续 6s)。

### 测试步骤

1. 设置→播放设置→点播播放器=系统播放器;搜索「奥德赛」→火狐采集→奥德赛(2026)→立即播放
2. 点视频区域调出控制条
3. 观察右侧剩余时长:小时格式完整显示(如 `-2:45:28`),无省略号
4. 点暂停:时间停止推进;再点恢复

---

## 2026-08-13 · 点播播放器引擎切换(失败兜底/带头部流)后控制菜单失灵:点按无效

### 问题现象

点播用 IJK 内核时(触发引擎失败兜底后),详情页播放器点屏幕控制菜单不出现、按钮点了没反应。

### 根因分析(实证)

- `setupEngine()` 用 `view.addSubview(engine.view)`(追加到最顶层)。
- 首次 viewDidLoad 顺序是 setupEngine→setupControls,`interactionView`(点按手势)/`controlsView`(按钮)在 engine.view 之上,正常。
- 但 `handleEngineFailure()`(IJK 播 AES-128 失败兜底换引擎)与 `ensureEngineForHeaders()`(带头部流换 VLC)在运行时**再次**调用 setupEngine,addSubview 把新引擎视图盖到 interactionView 和 controlsView 之上 → 视频层吞掉全部触摸:控制菜单调不出、按钮点不动。
- 实证:日志确认 IJK `load …/index.m3u8` → `FFP_MSG_ERROR: 0` → 兜底切系统播放器后 MediaToolbox 持续出帧;但控制层被盖,旧版点按无任何响应。

### 代码修改

**`TVBox/ViewControllers/VodPlayerViewController.swift`** `setupEngine()`:
- `view.addSubview(engine.view)` → `view.insertSubview(engine.view, at: 0)`(引擎视图永远垫底)
- 首次调用行为不变(当时尚无其他子视图),运行时重建引擎不再覆盖控制层。

### 验证

设置 VOD 内核=IJK,播放火狐 AES-128 流:日志 IJK load→FFP_MSG_ERROR→兜底系统播放器可播;点视频区域控制条正常出现(`00:06`/`-2:45:28`),暂停按钮生效(00:37 冻结),快进 +15s 生效。

### 测试步骤

1. 设置→播放设置→点播播放器=IJK播放器
2. 搜索「奥德赛」→火狐采集→奥德赛(2026)→立即播放(触发 IJK 失败→自动兜底)
3. 点视频区域:控制条出现
4. 点暂停:时间停止;点快进:时间 +15s

---

## 2026-08-13 · 火狐采集(AES-128 HLS)播放失败:IJK ffmpeg 未编入 crypto 协议

### 问题现象

火狐采集(type 1 HTTP API)点播失败。前轮已修直链分组(优先直链而非 hhyun 播放页),IJK 拿到 `https://play.hhuus.com/play/<id>/index.m3u8` 直链仍「播放失败」。

### 根因分析(实证)

- 火狐 hhm3u8 是 AES-128 HLS:`#EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x…0000`,分片绝对 URL,key 相对(解析到 play.hhuus.com)。Mac curl 全通,流 100% 有效。
- **IJKMediaFramework 二进制的 ffmpeg 未编入 crypto 协议**:`nm` 查符号 `ff_crypto_protocol` = 0 次;http/https/tcp/tls/hls/rtmp 全在,唯独缺 crypto;但「crypto+%s」「Unable to read key file」字符串在 → hls.c 拼装代码编入而协议本身未注册。
- ffmpeg n4.0 `hls.c` `open_input`:AES-128 分片按 `crypto+https://…` 经 crypto 协议打开 → `ffurl_find_protocol` 找不到 → 本地即失败(无 TLS、无分片打开事件、~17ms 后 `FFP_MSG_ERROR`)。
- 影响**所有 AES-128 HLS 源**,通用,非火狐特例。AVPlayer/VLC 原生支持 AES-128。

### 代码修改

**`TVBox/ViewControllers/VodPlayerViewController.swift`**:
- 新增 `handleEngineFailure()`:当前引擎播 m3u8 失败时通用兜底一次(`engineFallbackUsed` 防循环,每个 URL 只兜底一次):
  - IJK 失败 → 无自定义 header 退 `SystemPlaybackEngine`(AVPlayer),有 header 退 VLC(AVPlayer 无法携带)
  - 系统播放器失败 → VLC(最全兜底,不再换)
- `setupEngine()` onFailure 改为 `handleEngineFailure`;新增 `currentHeaders` 记录最近 header,兜底时原样带上。

### 验证

设置 VOD 内核=IJK,播放火狐 奥德赛(2026) hhm3u8:
- 日志:`[IJK] load url=…/index.m3u8` → `FFP_MSG_ERROR: 0` → 自动兜底系统播放器,MediaToolbox 持续出帧/出声,视频可播。
- 控制条、暂停、快进均正常(见上一条)。

### 测试步骤

1. 设置→播放设置→点播播放器=IJK播放器
2. 搜索「奥德赛」→火狐采集→奥德赛(2026)→立即播放
3. 视频正常播放(AES-128 经 AVPlayer 兜底;系统内核则直接可播),无「播放失败」提示
4. 日志观察 IJK load → FFP_MSG_ERROR → 无二次失败

---

## 2026-08-13 · iOS 去除 cardUi 路径全部硬编码兼容字符串:iOS 纯渲染零 jar 数据

### 问题现象

cardUi 契约化后 iOS 仍残留「硬编码兼容字符串」:排序卡兜底数组 `panSortFallbackOrders()`(WoGG 专属 `优汐｜夸父｜阿狸` 4 串)与三处契约字段默认值(`msg`→「清除成功」、`title`→「网盘排序」、`caption`→「使用微信扫码推送 Cookie 或 Token」),都是 iOS 复制 jar/安卓行为的兼容数据,与「iOS 纯渲染零改动」矛盾。

### 根因分析(实证)

- 契约已由 worker 保证字段齐全(clear 恒带 msg、sort 恒带 title+items、qr 恒带 caption+path);iOS 端 `?? "…"` 默认值是多余的 jar 兼容层,换 jar 场景下可能带错数据。
- 排序项本就是该 jar 自身 Pan 表生成的数据,**iOS 兜底数组 = 把 WoGG 数据硬塞进 iOS**,换 jar 时反而错(与 worker 侧「换 jar 降级 unknown 不塞别 jar 数据」原则矛盾)。
- **Token.jar 9 卡 toast(「清理成功」「刷新成功」等)保留**:实证记忆 tokenjar-404-function-cards——Token.jar 卡的响应 `ep.name` 是占位/常量(「根据提示操作」「领取成功」),真实结果只在 jar 安卓 Toast,响应里没有;这些 toast 是**唯一数据源**,不是可删的兼容重复串。

### 代码修改

**`TVBox/ViewControllers/DetailViewController.swift`**:
- 删 `panSortFallbackOrders()`(含 f61short 解码注释,整个方法移除)。
- `renderFunctionCard`:契约字段改为 guard 强校验——`clear` 需非空 drive;`sort` 需非空 items;`qr` 需非空 path;缺字段一律 `functionCardGenericFallback()`。不再有任何 `?? "…"` 兼容默认。
- `clearDriveCard(drive:successMsg:)`:`successMsg` 改 `String?`,缺失时 toast 通用「已执行「卡名」」。
- `showPanSortDialog(_:title:)`:`title` 改 `String?`,缺失时不显示标题(不再默认「网盘排序」)。
- `renderQRCard(caption:path:proxyUrl:)`:`path` 改非空强类型(call-site 已 guard);caption 缺失传空串。
- 新增 `cardActionName`(动态取 `video.name`,空时「该操作」);`functionCardGenericFallback` 复用之。
- **未改**:`handleFunctionCard`(Token.jar 9 卡 switch,toast 是必要数据源,注释保留)。

### 验证

- `./scripts/build-app.sh` BUILD SUCCEEDED,装机模拟器启动(PID 53697)。SourceKit「No such module 'UIKit'」为假诊断。
- grep 确认:优汐/夸父/阿狸/panSortFallbackOrders/使用微信扫码推送/网盘排序/清除成功 全部无残留;仅剩 Token.jar 9 卡必要 toast + 通用错误文案(清除失败/二维码生成失败/已执行「动态卡名」)。
- 逻辑等价:正常契约下(worker 恒返回齐全字段)行为与之前完全一致;仅缺字段场景从「错用硬编码默认」降级为「通用已执行 toast」。

### 测试步骤

1. WoGG「云盘配置」5 卡正常:清除阿里/夸克/UC 弹契约 msg、自定网盘排序弹 4 项列表(worker base 生成)、推送网盘授权弹二维码。
2. 手动断契约字段验证降级:worker cardUi 返回 `{type:"sort"}` 无 items → 通用「已执行」toast 而非硬编码排序。
3. Token.jar 9 卡回归:设置Token→扫码、Token显示→token 弹窗、清理缓存→清缓存+3s 退详情、其余各卡 toast 文案不变。

### 相关

功能卡链:[[tokenjar-404-function-cards]] [[wogg-function-cards-generic-handling]]。

### 问题现象

上一版 cardUi 契约把映射写死在 worker `handleCardUi` 的 switch(卡 id → 行为),用户指出:换一个 jar 就得反编译 jar、重新做映射,app 被锁死。同时手工测试发现**排序卡回归**:exact `panSort` 也返回 `unknown`(排序弹窗没了)。

### 根因分析(实证)

1. **switch 换 jar 不可复用**:卡 id 是 jar 专属,换 jar 必须解码+改码。
2. **`merge.kR$N.f61short` 字段反射在运行时拿不到(实证)**:jadx 反编译把字段改名成 `f61short`,但**运行时真名是混淆后的**,`getDeclaredField("f61short")` 抛 NoSuchFieldException → 之前「解码 f61short 验证排序」实际走的是**兜底硬编码串**,不是真解码。runtime 可靠路径是 `Pan.stringTable()`(静态 short[] **方法**,stringTable 按方法签名找)+ `decrypt(830,8,418)` → base=`优汐｜夸父｜阿狸`(handlePanSortData 一直能出 base,已实证)。

### 代码修改

**worker `RemoteServer.java`**:
- `handleCardUi` 解析链:`exactCardUi(卡 id,含别名)→ heuristicCardUi(卡 id+显示名关键词)→ unknown 兜底`。行为字符串 `clear:ali|quark|uc` / `sort` / `qr`。
- 新增 `exactCardUi`:Token/token/ali/aliyun/alipan→clear:ali、Quark/quark→clear:quark、UC/uc/udrive/ucdrive→clear:uc、panSort/sort/pan_sort→sort、pushCk/push/pushck→qr。
- 新增 `heuristicCardUi`(全部输入都是 jar 自身返回的**可见数据**:卡 id + 分类响应的卡名,换 jar **零配置**覆盖约定):排序/`sort`→sort;推送/授权/扫码/push/qr/scan→qr;清除/clear+盘关键词(阿里/token/ali→ali;夸克/quark→quark;uc盘/uc→uc)→clear:对应盘。
- 新增 `sortOrders(ClassLoader)`:**由该 jar 自身 Pan 表 base 生成** 4 排列(drives[0] 不位于末尾;中位顺序 parts[2]→parts[1] 与 WoGG 实测弹窗一致),base 来自 jar 自身数据,换 jar 用各自表;取不到返回空。
- `fillSort`:sort 取到 4 项才返回 sort,否则 false→调用方降级 unknown(不把别 jar 的排序硬塞给新 jar)。
- `handlePanSortData` 兼容端点改调 `sortOrders`;删无用 `staticShortField`(运行时字段名拿不到)。
- iOS 请求新增 `name` 参数(video.name = 分类响应卡名,启发式输入)。

**iOS `DetailViewController.swift`**:cardUi 请求加 `URLQueryItem(name:"name", value: video.name)`;渲染器不变(纯渲染)。

### 验证

- worker `assembleDebug` + 装机;8 项矩阵全过(worker 直打):
  - exact panSort → sort + 4 项(顺序对);heuristic 自定网盘排序 → sort 同 4 项。
  - 清除夸克Cookie→clear:quark;清除UC盘Cookie→clear:uc;清除阿里Token→clear:ali;推送网盘授权→qr。
  - **换 jar 测试**(Token.jar,无 Pan 类):sort → `unknown`,**不塞 WoGG 数据**。
  - panSortData 兼容端点 orders 正确。
- iOS `build-app.sh` 重装(见下条验证)。

### 测试步骤

1. WoGG → 云盘配置:5 卡行为不变(清卡提示清除成功、排序弹列表、推送弹二维码)。
2. 换源验证:任意新 jar 的功能卡,worker 按卡名关键词自动判定;不认识的卡 → 通用「已执行」toast(副作用照常执行)。

### 相关/后续

- 通用边界(诚实):排序项只能从该 jar 自身表取,换 jar 若表结构不同 → 该卡降级 unknown(功能仍执行,仅 UI 简化);清除/推送卡的盘(ali/quark/uc)是盘生态通用标识,跨 jar 有效。
- 上一版条目「功能卡通用化:worker do=cardUi 契约」的 f61short 字段解码部分已由本条更正为「base 生成」;memory 与 worker README 已同步。
- 网关无改动,不 bootJar。

---

## 2026-08-13 · 功能卡通用化:worker do=cardUi 契约 + iOS 纯渲染器(换源零改动)

### 问题现象

上一版(iOS 按 `video.id` 硬编码 switch)能逐卡复刻 WoGG 的 5 张功能卡,但用户问「换一个源、换一种 UI 显示,现在的逻辑能直接兼容吗」——不能:判别器/UI 组件通用,动作分派(`case "Token": clearDriveCard(drive:"ali")…`)硬编码,新源新卡必须改 iOS。同时发现两个硬伤:① worker `handlePanSortData` 用三重循环生成排序,第 3/4 项与 jar 真实顺序**对调**;② UI 分析报告建议的「钩 Init.show + AlertDialog 桩」在 worker 真实 Android 下不可行(jar 自带混淆 Init,`Init.show` 真弹 Toast,shadow 整个 Init 风险高)。

### 根因分析(实证)

1. **硬编码分派换源不可复用**:`handleCloudDriveConfigCard()` 的 switch 把「点一下做什么」写死在 iOS;换源换卡必须加 case。
2. **排序顺序错(实证)**:jar `merge.kR$N.f61short` 静态 short[] 表 + 4 组 (off,len,seed) = `{0,8,447}/{8,8,2620}/{16,8,1644}/{24,8,1871}` 解码(反编译 kR.java + python 脚本)真实 4 串 = `[优汐｜夸父｜阿狸, 优汐｜阿狸｜夸父, 阿狸｜优汐｜夸父, 夸父｜优汐｜阿狸]`;旧 worker 三重循环产出 `[…, 夸父优汐阿狸, 阿狸优汐夸父]`(第 3/4 对调)。iOS fallback 也写错。
3. **Init shadow 不可行**:jar 自带 `com.github.catvod.spider.Init`(`Init.show` → `new jM(str,2)` 主线程真弹 Toast;`init(Context)` 一串 C00xx 副作用),不是 JVM 桩假设的空壳;worker 侧 hook 需整体 shadow,高险高维护。

### 代码修改

**契约**:worker `do=cardUi&jarUrl&cardId` → `{type, drive, msg, title, items, caption, path}`,4 型:
`clear`(清 drive + 弹 msg)、`sort`(弹选择列表 items,顺序=jar 真实)、`qr`(拼 `proxyUrl+path` 弹二维码)、`unknown`(通用 toast)。

| 文件 | 改动 |
|---|---|
| `tvbox-worker/worker-android/…/server/RemoteServer.java` | `handleProxy` 增 `do=cardUi` 分发;新增 `handleCardUi`(卡 id→契约:Token/Quark/UC→clear ali/quark/uc、panSort→sort(解码 f61short 4 串)、pushCk→qr(path=`/proxy?do=input&_jar=<MD5.encode(jarUrl)>`)、其余→unknown);新增 `panSortOrders(ClassLoader)` 优先解码 `com.github.catvod.spider.merge.kR$N.f61short`,兜底硬编码 jar 真实 4 串;新增 `staticShortField(Class,String)` 私有字段反射 helper;`handlePanSortData` 改调 `panSortOrders`(**修排序顺序**);加 `import com.github.tvbox.osc.util.MD5` |
| `TVBox/ViewControllers/DetailViewController.swift` | `handleCloudDriveConfigCard()` 改 `Void`:GET `/proxy?do=cardUi&jarUrl&cardId=video.id` → `renderFunctionCard` 按 type 纯渲染(clear→`clearDriveCard(drive:successMsg:)`、sort→`showPanSortDialog(items,title:)`、qr→`renderQRCard(caption:path:)`、unknown→`functionCardGenericFallback()`);删旧 `presentPanSortDialog`/`presentPushCKQR`;`panSortFallbackOrders()` 改 jar 真实顺序;`checkDownloadType` 内 `isFunctionCard` 分支不再取返回值(渲染器自兜底) |

### 验证

- **worker 编译**:`./gradlew assembleDebug` BUILD SUCCESSFUL;装机 + `am start` + `adb forward tcp:9090 tcp:9090`,health OK。
- **worker 直打**:`cardUi` 5 卡全通过,`panSort` 的 items = jar 真实 4 串(第 3/4 已修正)、`pushCk` 的 `_jar=531d8185fcf3609ccf31bda56e059efc`(=jarUrl 串 md5,与 iOS 一致)、未知卡 → `{type:"unknown"}`。
- **经网关 8090 全链**:5 卡 + unknown 一致;`/proxy?do=input&_jar=531d…` 返回输入页 HTML(QR 目标可达);health UP。
- **iOS 构建**:`./scripts/build-app.sh` BUILD SUCCEEDED,装机 + 恢复 `spider_proxy_url` + 启动(PID 38228)。

### 测试步骤

1. WoGG → 云盘配置:5 张卡点击行为与上一版逐卡复刻一致(清除→提示清除成功、排序→弹列表、推送→弹二维码)。
2. 换源验证通用性:任意新源的功能卡,只需 worker `handleCardUi` 加一条卡 id→契约映射,iOS 零改动。

### 相关/后续

- worker + iOS 均有代码改动 → worker APK 已重建装机;iOS 已重建装机(网关无改动,不 bootJar)。
- 通用边界(诚实):「每张卡点一下执行什么副作用」本质源相关,无法纯数据化——但已收敛到「worker 配一条数据,iOS 零改动」;判别器(`isFunctionCard`)、msg 支持、UI 组件仍通用。
- 不 hook jar `Init`/`AlertDialog`(风险高,见根因 3);契约式转发是该架构下的通用解。
- memory `wogg-function-cards-generic-handling.md` 已按 cardUi 契约重写;worker README 已补 §cardUi。

---

## 2026-08-13 · WoGG「云盘配置」5 张功能卡逐卡复刻安卓行为(worker 新端点 + iOS 分派)

### 问题现象

上一版把 5 张功能卡统一处理成 toast「已执行「卡名」」+ 3s 退出详情,但安卓端每张卡行为不同:清除阿里Token → 直接提示「清除成功」;清除夸克Cookie → 直接提示「清除成功」;清除UC盘Cookie → 直接 toast「清除成功」;自定网盘排序 → 弹「网盘排序」列表弹窗(jar 里取到的排列);推送网盘授权 → 弹二维码扫码界面。且安卓不会进入详情页。

### 根因分析(实证)

1. **5 张卡的 video.id 即 jar 内 C0011.m255 分派串**(反编译比对 `list.get(0)`):`Token`/`Quark`/`UC`/`panSort`/`pushCk`。全部返回同一伪模板 `{"list":[{"vod_id":"","vod_name":"","vod_play_from":"Token","vod_play_url":"正片$http"}]}`(无 msg、无 play404、无真实 URL)。
2. **副作用在 jar detailContent 时已执行**(jar prefs + 内存 cookie 字段全清,纯本地无网络,实测);**iOS 收不到 jar 的设备 Toast**(jar 用 `Init.run(new Cu(msg),1000)` 弹安卓 Toast)。且 worker 的 `savedCookies`(ConcurrentHashMap)与 `auth_cookies.xml`(SharedPreferences 持久)不清 → 下次建 spider 时 `injectCookiesToJar` 会把已清 drive 的 cookie 重新注入,worker 重启读盘又恢复。
3. **排序数据在 jar 的 Pan 字符串表**:`decrypt(f41short, {830,8,418})` = `优汐｜夸父｜阿狸`,分隔符全角 `｜`(U+FF5C);worker 反射 `Pan.m610()` 静态 short[] 取表可复算;4 种排列全部「优汐不位于末尾」(用户截图 OCR 实证)。
4. **pushCk 不是本地弹码**:安卓 `showInputQRCode` 弹的二维码内容 = 代理输入页 URL(扫码用微信打开输入页,粘贴推送)。iOS 需构造 `{gateway}/proxy?do=input&_jar=<md5(jarUrl)>`;网关 `ProxyRewrite.WORKER_9978` 已把输入页 JS 里 `fec0::…:9978` 改写为网关 base 并追加 `_jar`(任务 #54 已具备)。

### 代码修改

| 文件 | 改动 |
|---|---|
| `tvbox-worker/worker-android/…/server/RemoteServer.java` | `handleProxy` 在 live/go 分支前新增 `do=clearCookie` / `do=panSortData` 拦截;`handleClearCookie`:drive 归一化 ali*/quark*/uc|udrive → 清 savedCookies + prefs `.remove().apply()`,返回 `{"status":"ok","msg":"清除成功"}`;`handlePanSortData`:`jarLoader.loadUrl(jarUrl)` → `stringTable(Class.forName("com.github.catvod.spider.Pan"))` → `decrypt(table,{830,8,418})` → 按 `｜` 拆三盘 → 生成优汐不末尾 4 排列 → 返回 base/drives/orders;新增 `jsonRes` helper。JSONException 全部 try/catch 包裹 |
| `TVBox/ViewControllers/DetailViewController.swift` | `handleCloudDriveConfigCard()` 按 `video.id` 分派:Token→`clearDriveCard("ali")`、Quark→`clearDriveCard("quark")`、UC→`clearDriveCard("uc")`、panSort→`presentPanSortDialog()`、pushCk→`presentPushCKQR()`;未识别返回 false 走通用「已执行」toast 兜底。`clearDriveCard` GET `/proxy?do=clearCookie&drive=X` → 成功 toast「清除成功」+2s 退详情 / 失败 toast+3s。`presentPanSortDialog` GET `/proxy?do=panSortData&jarUrl=` → 弹 `UIAlertController(actionSheet,title:网盘排序)`,选中 ✓ 标记 + 存 `UserDefaults` + toast,失败用 `panSortFallbackOrders()` 兜底。`presentPushCKQR` GET `/proxy?do=input&_jar=<md5>` → `SpiderAuthAlert.qrImage` → `SpiderAuthQRViewController(caption:使用微信扫码推送 Cookie 或 Token)`,onClose 退详情 |
| `TVBox/Views/SpiderAuthOverlayView.swift` | `qrImage(from:)` 由 `private func` 改 `static func`(推送卡复用);scanTapped 内调用点改 `Self.qrImage(from:)`(**修复 BUILD FAILED**:`error: static member 'qrImage' cannot be used on instance of type 'SpiderAuthAlert'`) |
| `TVBox/Models/Models.swift` | `HawkConfig` 加 `static let PAN_SORT_ORDER = "pan_sort_order"` |

### 验证

- **worker**:`cd tvbox-worker/worker-android && ./gradlew assembleDebug` 通过,`adb install -r` + `am start` + `adb forward tcp:9090 tcp:9090`,进程存活(pidof)。
- **clearCookie 三 drive**(经网关 8090):`/proxy?do=clearCookie&drive=ali|quark|uc` 均返回 `{"status":"ok","msg":"清除成功"}`;**实证清持久化**:三连清后 worker `auth_cookies.xml` 实测变 `<map />`(run-as cat,不只看状态串)。
- **panSortData**(经网关,`jarUrl=https://raw.liucn.cc/box/fty.jar`):`{"status":"ok","base":"优汐｜夸父｜阿狸","drives":["优汐","夸父","阿狸"],"orders":["优汐｜夸父｜阿狸","优汐｜阿狸｜夸父","夸父｜优汐｜阿狸","阿狸｜优汐｜夸父"]}`。
- **pushCk input 页**(经网关,`_jar=531d8185fcf3609ccf31bda56e059efc`):返回输入页 HTML;grep 计数 **fec0=0 / :9978=0 / android-worker=0**;apiUrl 已改写为 `http://127.0.0.1:8090/proxy?do=UC&type=input&关注公众号[神秘的哥哥们]=&_jar=531d…`(三盘各一条)。
- **iOS 构造一致性**:`printf '%s' "https://raw.liucn.cc/box/fty.jar" | md5` = `531d8185fcf3609ccf31bda56e059efc` = iOS `SourceService.md5Hex` 同算法 → iOS 生成的二维码 URL 与实测通过的工作 URL 逐字节一致。
- **iOS 构建**:`./scripts/build-app.sh` BUILD SUCCEEDED,装机 + 恢复 `spider_proxy_url=http://127.0.0.1:8090` + 启动(模拟器 iPhone 16 Booted)。

### 测试步骤

1. 打开 WoGG 源 → 云盘配置 tab。
2. 清除阿里Token → toast「清除成功」+ 2s 退详情;清除夸克Cookie / 清除UC盘Cookie 同。
3. 自定网盘排序 → 弹「网盘排序」列表(jar 排列,选中项 ✓);选择后 toast「已选择排序:…」。
4. 推送网盘授权 → 弹二维码遮罩(微信扫码打开输入页推送 Cookie/Token),关闭后退详情。
5. 验证持久化被清:清除后 worker `run-as com.tvbox.worker cat …/auth_cookies.xml` 应无对应 drive key。

### 相关/后续

- 网关无代码改动 → 无 bootJar;worker 有代码改动 → 已重建 APK 装机。
- **已确认设计决定**:清除卡不碰 iOS `ALI_TOKEN` UserDefaults(Token.jar 源登录态,安卓上 WoGG 清 Ali 不会登出 Token.jar 源);排序选择仅本地记录 + toast(jar walk 顺序 iOS 无法影响,纯 UI 对齐);pushCk 不轮询(无登录 token,扫码后在输入页直接推送)。
- 上一版统一处理条目见下方「WoGG「云盘配置」功能卡误弹下载确认 → 通用「功能卡」处理」;memory `wogg-function-cards-generic-handling.md` 已按本条目重写。

---

## 2026-08-13 · WoGG「云盘配置」功能卡误弹下载确认 → 通用「功能卡」处理(iOS)

### 问题现象

WoGG(fty.jar)源「云盘配置」tab 里 5 张功能卡(清除阿里Token / 清除夸克Cookie / 清除UC盘Cookie / 自定网盘排序 / 推送网盘授权),在 iOS 上点进去会进详情页并弹「是否下载「该应用」?」下载确认;安卓端只弹 Toast + 空详情,不跳详情页。

### 根因分析(实证)

1. **detailContent 返回伪内容模板**(worker/gateway 实测,5 张卡完全一致):
   `{"list":[{"vod_id":"","vod_name":"","vod_pic":"","vod_play_from":"Token","vod_play_url":"正片$http"}]}`
   → iOS `isDownloadPseudoSource`(vod_id/vod_name 都空)判定为真。
2. **伪集数 URL 无 scheme**:`正片$http` 拆成 Episode(name:"正片", url:"http"),url 不含 `://` 且非 play404 → `isDownloadTypeURL` 判定为真 → `checkDownloadType()` 误走 `presentDownloadConfirm()`。**下载确认的 url 其实是 `Token` 等卡片标识,`URL(string:)` 必然 nil → "下载地址无效"。**
3. **卡片 id 即功能标识**:反编译 fty.jar(混淆字符串表 f47short + C0001.m37 解密 `char=table[i+idx]^xor`)解码 detailContent 的 5 个分派串 = `panSort`/`Token`/`Quark`/`UC`/`pushCk`,与分类返回的 `vod_id` 一一对应;返回模板无 `msg`、无 play404(**与 Token.jar 的 `$play404` 机制不同**)。
4. **副作用在 jar 内执行,结果消息发不到 iOS**:jar 用 `Init.run(new Cu(msg),1000)` 在安卓端弹设备 Toast(实测每张卡 detailContent 无任何出站网络请求,纯内存/本地副作用);iOS 只能拿到伪内容模板,拿不到结果消息。
5. **安卓端"不跳详情页"的真相**:TVBox `DetailActivity` 对响应 `msg` 字段(非空且≠"数据列表")弹 Toast + `showEmpty()`;WoGG 卡走的是 jar 设备 Toast + 空详情,页面形同未跳转。
6. **下载型 vs 功能卡的判别器**:下载型伪视频(蜂蜜商店 `FongMi$FongMi`)下载依赖**被点卡片的 `video.id` 是真实 APK 地址(带 scheme)**(`performAppDownload` 用 `URL(string: video.id)`);WoGG 功能卡的 `video.id` = 卡片标识(`Token`/`Quark`/…,无 scheme)。**`video.id` 是否含 `://` 即可通用区分。**

### 代码修改

| 文件 | 改动 |
|---|---|
| `TVBox/Models/Models.swift` | `VodInfo` 加 `var msg: String = ""`(detailContent 响应顶层 msg,对齐安卓) |
| `TVBox/Services/SourceService.swift` | `parseDetail` 解析顶层 `obj["msg"]` 写入 `VodInfo.msg` |
| `TVBox/ViewControllers/DetailViewController.swift` | ① `loadDetail` 完成后先 `handleResponseMsgIfPresent()`(带非空 msg 且≠"数据列表" → 弹 msg + 3s 退出详情,对齐安卓 showEmpty,处理完 return);② `checkDownloadType()` 分流:被点卡片 `video.id` 不含 `://` → 功能卡 → 弹「已执行「卡名」」+ 3s 退出详情;含 `://` → 仍弹下载确认(蜂蜜商店不受影响);③ 新增 `isFunctionCard` + `handleResponseMsgIfPresent` |

### 验证

- 构建: `./scripts/build-app.sh` BUILD SUCCEEDED,装机启动。
- 端到端(模拟器实点):点「清除夸克Cookie」卡 → 详情页 Toast **「已执行「清除夸克Cookie」」**,无下载确认;3 秒后自动退回云盘配置分类列表。
- 5 张卡 worker 端逐一触发,返回模板完全一致,无网络请求(副作用纯 jar 内存/本地)。

### 测试步骤

1. 打开 WoGG 源 → 云盘配置 tab。
2. 点任意一张卡(如清除夸克Cookie)→ 应弹「已执行「清除夸克Cookie」」Toast,3 秒后自动返回,不弹下载确认。

### 相关/后续

- **通用性**:判别器(伪内容 + `video.id` 无 `://`)与 msg 字段处理均不特判 WoGG,其他源的功能卡可复用;play404(Token.jar)走既有 `handleFunctionCard`,不受影响。
- **后续观察**:Quark 卡清的是 jar 内存 cookie(无网络);worker 的 `auth_cookies.xml` 仍存有 quark cookie,worker 重启后 jar 类加载可能重新读盘恢复——是否需要在 iOS/worker 层联动清持久化,待用户实测决定。

---

## 2026-08-13 · Quark 扫码「成功」后重试仍弹授权(cookie 被空格化 + 二次换票)

### 问题现象

夸克网盘扫码显示登录成功,但重新点「立即播放」仍弹出「请输入 cookie」授权弹窗,循环往复。

### 根因分析(实证)

1. **`__pus` cookie 值被空格化**:
   - UC/Quark 的 `__pus` 等 cookie 值是 **base64**,合法值**不含空格**。
   - 传输层(URL 解码/重复交换)把 `+` 解析成空格 → `WiHMz+TlKQL` 变成 `WiHMz TlKQL`。
   - **实证**:空格版 cookie curl 发往 quark → `500 inner error` / `401 guest`;还原成 `+` → `200 OK`。
2. **authPoll 同 token 二次换票覆盖有效登录态**:
   - iOS 轮询会并发/重复发送相同 token 的 `authPoll`。
   - 服务端对同一 `service_ticket` **二次兑换**返回**被重置的** `__pus`(空格版)→ **覆盖**内存 + XML 中已存的**有效**登录态。
   - 用户重试 → 空格 cookie 401 → iOS 认为未授权 → 反复弹窗。

### 代码修改

**文件**: `tvbox-worker/worker-android/app/src/main/java/com/github/tvbox/osc/server/RemoteServer.java`

| # | 位置 | 改动 |
|---|------|------|
| 1 | 字段区 | 新增 `authorizedTokens`(ConcurrentHashMap Set)+ `normalizeCookie()`(value 空格→`+` 还原,幂等安全) |
| 2 | `handleAuthPoll` | 幂等短路:同 token 已换票成功 → 直接回 `ok` + 缓存 cookie,不再二次换票 |
| 3 | `handleAuthPoll` 成功交换点 | `cookie = normalizeCookie(cookie)` + `authorizedTokens.add(token)` 后再存 |
| 4 | `injectPushedCookie` | iOS 推送的 cookie 也过 `normalizeCookie()` |
| 5 | `loadSavedCookies` | 磁盘恢复的 cookie 过 `normalizeCookie()` |
| 6 | `httpSetCookie` | 换票返回值过 `normalizeCookie()` |
| 7 | `injectCookiesToJar` | **拦截器无条件安装**:原 `savedCookies.isEmpty()` 时提前 return → 清 cookie 后拦截器不装 → `jarWalkShares` 空 → 授权占位注入不了。改为无条件先 `installHttpLogging` |
| 8 | `panDetailFallback` | 死链文案不挡兜底:jar 返回「此线路失效…」(无 `://`)作 `vod_play_url` 被误判为「有播放数据」→ 改为 `pu.contains("://")` 才算真实播放数据 |

### 验证

- 清 cookie 后 worker 直打 `ids=["129872"]`(地缚煞星,Quark-only)→ `play_from=网盘授权`、`play_url=The Boy from Below…mp4$https://pan.quark.cn/s/6bcae7a3e7e0`(授权占位,登录后重试同 URL → `panShareSession` 出流)。
- 恢复 cookie → `video-play-h-zb.drive.quark.cn/…` 真实流可播。
- 重启后 `loadSavedCookies` normalize 生效(内存/XML 均 `+` 完好,logcat 无二次 restore 覆盖)。

### 测试步骤

1. 打开电影详情 → 应自动弹夸克扫码授权弹窗。
2. 扫码登录 → authPoll 成功(幂等保护,不再被二次换票覆盖)。
3. 重新点「立即播放」→ 应直接出流播放,不再弹授权。

### 相关

- 详细文档:`tvbox-worker/README-WoGG-UC-share-fallback.md` §11
- 已同步 memory:`quark-cookie-plus-space-corruption`
