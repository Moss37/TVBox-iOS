from docx import Document
from docx.shared import Inches, Pt, RGBColor
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.enum.table import WD_TABLE_ALIGNMENT, WD_CELL_VERTICAL_ALIGNMENT
from docx.enum.section import WD_SECTION
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.enum.style import WD_STYLE_TYPE
from docx.enum.text import WD_BREAK
from datetime import date

OUT = "/Users/yung/Documents/Coding/iOS/TVBox-iOS/docs/TVBox_Android_Spider_Proxy_Deployment_Design.docx"

BLUE = "2E74B5"
DARK = "1F4D78"
INK = "172B3A"
MUTED = "667085"
LIGHT = "E8EEF5"
PALE = "F4F6F9"
GRAY = "F2F4F7"
GREEN = "E8F3EC"
GOLD = "FFF4CE"
RED = "FDECEC"
WHITE = "FFFFFF"
BLACK = "111111"

doc = Document()
sec = doc.sections[0]
sec.page_width = Inches(8.5)
sec.page_height = Inches(11)
sec.top_margin = Inches(0.8)
sec.bottom_margin = Inches(0.75)
sec.left_margin = Inches(0.9)
sec.right_margin = Inches(0.9)
sec.header_distance = Inches(0.38)
sec.footer_distance = Inches(0.38)


def set_font(run, size=10.5, bold=False, color=BLACK, italic=False, name="Arial"):
    run.font.name = name
    run._element.get_or_add_rPr().rFonts.set(qn("w:ascii"), name)
    run._element.get_or_add_rPr().rFonts.set(qn("w:hAnsi"), name)
    run._element.get_or_add_rPr().rFonts.set(qn("w:eastAsia"), "PingFang SC")
    run.font.size = Pt(size)
    run.bold = bold
    run.italic = italic
    run.font.color.rgb = RGBColor.from_string(color)


def set_repeat_table_header(row):
    tr_pr = row._tr.get_or_add_trPr()
    tbl_header = OxmlElement("w:tblHeader")
    tbl_header.set(qn("w:val"), "true")
    tr_pr.append(tbl_header)


def set_cell_shading(cell, fill):
    tc_pr = cell._tc.get_or_add_tcPr()
    shd = tc_pr.find(qn("w:shd"))
    if shd is None:
        shd = OxmlElement("w:shd")
        tc_pr.append(shd)
    shd.set(qn("w:fill"), fill)


def set_cell_margins(cell, top=90, start=120, bottom=90, end=120):
    tc = cell._tc
    tc_pr = tc.get_or_add_tcPr()
    tc_mar = tc_pr.first_child_found_in("w:tcMar")
    if tc_mar is None:
        tc_mar = OxmlElement("w:tcMar")
        tc_pr.append(tc_mar)
    for margin, value in (("top", top), ("start", start), ("bottom", bottom), ("end", end)):
        node = tc_mar.find(qn(f"w:{margin}"))
        if node is None:
            node = OxmlElement(f"w:{margin}")
            tc_mar.append(node)
        node.set(qn("w:w"), str(value))
        node.set(qn("w:type"), "dxa")


def set_table_geometry(table, widths):
    total = sum(widths)
    table.autofit = False
    table.alignment = WD_TABLE_ALIGNMENT.LEFT
    tbl_pr = table._tbl.tblPr
    tbl_w = tbl_pr.find(qn("w:tblW"))
    if tbl_w is None:
        tbl_w = OxmlElement("w:tblW")
        tbl_pr.append(tbl_w)
    tbl_w.set(qn("w:w"), str(total))
    tbl_w.set(qn("w:type"), "dxa")
    tbl_ind = tbl_pr.find(qn("w:tblInd"))
    if tbl_ind is None:
        tbl_ind = OxmlElement("w:tblInd")
        tbl_pr.append(tbl_ind)
    tbl_ind.set(qn("w:w"), "120")
    tbl_ind.set(qn("w:type"), "dxa")
    grid = table._tbl.tblGrid
    for child in list(grid):
        grid.remove(child)
    for width in widths:
        col = OxmlElement("w:gridCol")
        col.set(qn("w:w"), str(width))
        grid.append(col)
    for row in table.rows:
        for idx, cell in enumerate(row.cells):
            width = widths[min(idx, len(widths) - 1)]
            tc_pr = cell._tc.get_or_add_tcPr()
            tc_w = tc_pr.find(qn("w:tcW"))
            if tc_w is None:
                tc_w = OxmlElement("w:tcW")
                tc_pr.append(tc_w)
            tc_w.set(qn("w:w"), str(width))
            tc_w.set(qn("w:type"), "dxa")
            set_cell_margins(cell)


styles = doc.styles
normal = styles["Normal"]
normal.font.name = "Arial"
normal._element.rPr.rFonts.set(qn("w:eastAsia"), "PingFang SC")
normal.font.size = Pt(10.5)
normal.font.color.rgb = RGBColor.from_string(BLACK)
normal.paragraph_format.space_after = Pt(6)
normal.paragraph_format.line_spacing = 1.2

for style_name, size, color, before, after in (
    ("Heading 1", 16, BLUE, 16, 8),
    ("Heading 2", 13, BLUE, 12, 6),
    ("Heading 3", 11.5, DARK, 9, 4),
):
    style = styles[style_name]
    style.font.name = "Arial"
    style._element.rPr.rFonts.set(qn("w:eastAsia"), "PingFang SC")
    style.font.size = Pt(size)
    style.font.bold = True
    style.font.color.rgb = RGBColor.from_string(color)
    style.paragraph_format.space_before = Pt(before)
    style.paragraph_format.space_after = Pt(after)
    style.paragraph_format.keep_with_next = True

for style_name in ("List Bullet", "List Number"):
    style = styles[style_name]
    style.font.name = "Arial"
    style._element.rPr.rFonts.set(qn("w:eastAsia"), "PingFang SC")
    style.font.size = Pt(10.5)
    style.paragraph_format.left_indent = Inches(0.375)
    style.paragraph_format.first_line_indent = Inches(-0.188)
    style.paragraph_format.space_after = Pt(4)
    style.paragraph_format.line_spacing = 1.2

code_style = styles.add_style("Code Block", WD_STYLE_TYPE.PARAGRAPH)
code_style.font.name = "Menlo"
code_style._element.rPr.rFonts.set(qn("w:ascii"), "Menlo")
code_style._element.rPr.rFonts.set(qn("w:hAnsi"), "Menlo")
code_style._element.rPr.rFonts.set(qn("w:eastAsia"), "PingFang SC")
code_style.font.size = Pt(8.3)
code_style.font.color.rgb = RGBColor.from_string(INK)
code_style.paragraph_format.left_indent = Inches(0.18)
code_style.paragraph_format.right_indent = Inches(0.12)
code_style.paragraph_format.space_before = Pt(4)
code_style.paragraph_format.space_after = Pt(7)
code_style.paragraph_format.line_spacing = 1.08
code_style.paragraph_format.keep_together = True


def add_page_number(paragraph):
    paragraph.alignment = WD_ALIGN_PARAGRAPH.RIGHT
    run = paragraph.add_run("第 ")
    set_font(run, 8.5, color=MUTED)
    fld = OxmlElement("w:fldSimple")
    fld.set(qn("w:instr"), "PAGE")
    paragraph._p.append(fld)
    run = paragraph.add_run(" 页")
    set_font(run, 8.5, color=MUTED)


header = sec.header.paragraphs[0]
header.text = "TVBox Android Spider Proxy | 实施设计"
set_font(header.runs[0], 8.5, bold=True, color=MUTED)
header.alignment = WD_ALIGN_PARAGRAPH.RIGHT
add_page_number(sec.footer.paragraphs[0])


def p(text="", bold_prefix=None, style=None, after=None, keep=False):
    para = doc.add_paragraph(style=style)
    if bold_prefix and text.startswith(bold_prefix):
        r1 = para.add_run(bold_prefix)
        set_font(r1, bold=True)
        r2 = para.add_run(text[len(bold_prefix):])
        set_font(r2)
    else:
        r = para.add_run(text)
        set_font(r)
    if after is not None:
        para.paragraph_format.space_after = Pt(after)
    para.paragraph_format.keep_together = keep
    return para


def bullet(text):
    return p(text, style="List Bullet")


def number(text):
    return p(text, style="List Number")


def h1(text):
    return doc.add_heading(text, level=1)


def h2(text):
    return doc.add_heading(text, level=2)


def h3(text):
    return doc.add_heading(text, level=3)


def callout(label, text, fill=PALE):
    table = doc.add_table(rows=1, cols=1)
    set_table_geometry(table, [9360])
    cell = table.cell(0, 0)
    set_cell_shading(cell, fill)
    cell.vertical_alignment = WD_CELL_VERTICAL_ALIGNMENT.CENTER
    para = cell.paragraphs[0]
    para.paragraph_format.space_after = Pt(0)
    r = para.add_run(label + "  ")
    set_font(r, 10, bold=True, color=DARK)
    r = para.add_run(text)
    set_font(r, 10, color=INK)
    doc.add_paragraph().paragraph_format.space_after = Pt(1)


def table(headers, rows, widths, font_size=8.8):
    t = doc.add_table(rows=1, cols=len(headers))
    t.style = "Table Grid"
    set_table_geometry(t, widths)
    for idx, text in enumerate(headers):
        c = t.rows[0].cells[idx]
        set_cell_shading(c, LIGHT)
        c.vertical_alignment = WD_CELL_VERTICAL_ALIGNMENT.CENTER
        para = c.paragraphs[0]
        para.paragraph_format.space_after = Pt(0)
        r = para.add_run(text)
        set_font(r, font_size, bold=True, color=INK)
    set_repeat_table_header(t.rows[0])
    for row_idx, values in enumerate(rows):
        cells = t.add_row().cells
        for idx, value in enumerate(values):
            if row_idx % 2 == 1:
                set_cell_shading(cells[idx], "FAFBFC")
            cells[idx].vertical_alignment = WD_CELL_VERTICAL_ALIGNMENT.CENTER
            para = cells[idx].paragraphs[0]
            para.paragraph_format.space_after = Pt(0)
            para.paragraph_format.line_spacing = 1.08
            r = para.add_run(str(value))
            set_font(r, font_size, color=BLACK)
    set_table_geometry(t, widths)
    doc.add_paragraph().paragraph_format.space_after = Pt(1)
    return t


def code(text):
    para = doc.add_paragraph(style="Code Block")
    p_pr = para._p.get_or_add_pPr()
    shd = OxmlElement("w:shd")
    shd.set(qn("w:fill"), "F6F8FA")
    p_pr.append(shd)
    for i, line in enumerate(text.strip("\n").split("\n")):
        r = para.add_run(line)
        set_font(r, 8.3, color=INK, name="Menlo")
        if i < len(text.strip("\n").split("\n")) - 1:
            r.add_break()
    return para


def page_break():
    doc.add_page_break()


# Cover
for _ in range(3):
    doc.add_paragraph()
kicker = doc.add_paragraph()
kicker.alignment = WD_ALIGN_PARAGRAPH.CENTER
r = kicker.add_run("PRODUCTION IMPLEMENTATION DESIGN")
set_font(r, 10, bold=True, color=BLUE)
kicker.paragraph_format.space_after = Pt(18)

title = doc.add_paragraph()
title.alignment = WD_ALIGN_PARAGRAPH.CENTER
title.paragraph_format.space_after = Pt(8)
r = title.add_run("TVBox Android Spider Proxy")
set_font(r, 27, bold=True, color=INK)
subtitle = doc.add_paragraph()
subtitle.alignment = WD_ALIGN_PARAGRAPH.CENTER
subtitle.paragraph_format.space_after = Pt(24)
r = subtitle.add_run("面向公网多用户的 Android 原生执行节点部署方案")
set_font(r, 15, color=DARK)

callout("推荐结论", "保留现有 Spring Boot 作为公网 API 网关，将 JAR/DEX/JS Spider 执行下沉到隔离的 Android Worker 池。生产环境以独立 Linux 虚拟机承载 Redroid，公网不直接暴露 Android。", GREEN)

meta = table(
    ["项目", "内容"],
    [
        ("文档状态", "可实施设计 v1.0"),
        ("适用代码", "TVBox-iOS / tvbox-proxy / TVBoxOS-main"),
        ("目标环境", "Ubuntu 22.04/24.04 LTS + Docker + KVM + Redroid"),
        ("编制日期", "2026-08-11"),
        ("目标读者", "后端、Android、iOS、DevOps、安全与运维人员"),
    ],
    [1800, 7560],
    9.5,
)

page_break()

h1("文档导航")
for item in [
    "1. 执行摘要与架构决策",
    "2. 现状、问题与设计目标",
    "3. 总体架构与请求数据流",
    "4. Android Worker 详细设计",
    "5. Spring Boot 网关详细设计",
    "6. 接口、状态与缓存设计",
    "7. 服务器与 Redroid 部署方案",
    "8. 安全隔离与公共服务防护",
    "9. 可观测性、容量与高可用",
    "10. 分阶段实施计划",
    "11. 测试、验收、发布与回滚",
    "附录 A-D：目录结构、配置样例、命令清单、验收矩阵",
]:
    bullet(item)

callout("使用方式", "按第 10 节分阶段实施。先完成单 Worker 闭环，再加入路由、鉴权和隔离；不要一开始就做自动扩缩容。文中的端口、环境变量、接口字段和验收命令可以直接作为实现基线。", GOLD)

h1("1. 执行摘要与架构决策")
h2("1.1 最终决策")
p("采用“公网网关 + Android 原生 Worker 池”两层架构。现有 Spring Boot 服务继续承载稳定的 HTTP API、认证、限流、缓存、排队和观测；Android Worker 使用 TVBoxOS 原生 DexClassLoader、Context、SharedPreferences、Room、QuickJS 和 OkHttp 执行 Spider。")
p("不再将“为每个源补 JVM Android Stub”作为长期路线。该路线可以保留为降级或低风险源的快速通道，但不作为公共服务的兼容性承诺。")

h2("1.2 关键原则")
table(
    ["原则", "实施含义"],
    [
        ("兼容性优先", "执行语义以 Android TVBoxOS 为准，不对 Spider 字节码做不必要转换。"),
        ("Android 不暴露公网", "客户端只访问 HTTPS 网关；Worker 仅监听宿主机回环或私有网络。"),
        ("远程代码必须隔离", "Redroid 运行在专用 VM/节点；不与数据库、密钥服务或业务宿主机共用信任域。"),
        ("按 Spider 指纹粘性路由", "同一 spider/jar/api/ext 尽量命中同一 Worker，复用 Dex 和 JS 缓存。"),
        ("有界执行", "每次调用有超时、并发、响应大小和出网范围限制。"),
        ("接口稳定", "iOS 继续使用现有 /api/spider/* 语义，迁移期间无须同步大改。"),
    ],
    [2100, 7260],
)

h2("1.3 范围")
bullet("包含：JAR/DEX Spider、JS Spider、首页、分类、详情、搜索、播放、代理回调、缓存、鉴权、限流、部署、监控和回滚。")
bullet("包含：单机 MVP 到多 Worker 生产拓扑。")
bullet("不包含：内容源本身的可用性保证、第三方账号授权、版权合规判断、播放器内核实现。")

page_break()

h1("2. 现状、问题与设计目标")
h2("2.1 当前系统")
table(
    ["组件", "当前职责", "主要问题"],
    [
        ("TVBox iOS", "解析配置并调用本地/远程 Spider 代理", "依赖代理是否正确实现 Android Spider 语义。"),
        ("tvbox-proxy", "Spring Boot 中下载、转换、加载 JAR/DEX，并运行 GraalJS", "需要持续模拟 Android API；不同源会触发新的缺失类、Context、数据库或原生库问题。"),
        ("TVBoxOS-main", "Android 原生 TVBox 参考实现", "具备真实运行环境，但目前没有可远程调用的无界面 HTTP Worker。"),
    ],
    [1900, 3300, 4160],
)

h2("2.2 根因")
bullet("Spider 并不是纯 Java 插件。大量实现假设 android.content.Context、SharedPreferences、Room、SQLite、WebView、Looper、原生 SO 或应用单例真实存在。")
bullet("DEX 转 JAR 只能解决字节码载入格式，无法复制 Android 框架行为。")
bullet("JS Spider 依赖 Android QuickJS 注入的 req、local、pdfh、pdfa、pd 等桥接，GraalJS 只能逐项重建。")
bullet("部分源还依赖本机端口、Token、Cookie 或历史状态，即使方法签名相同也会因环境不同失败。")

h2("2.3 可量化目标")
table(
    ["目标", "MVP 验收值", "生产目标"],
    [
        ("Android 兼容性", "指定回归源集成功率 >= 90%", "已准入源集成功率 >= 97%"),
        ("可用性", "单节点人工恢复", "月度 API 可用性 >= 99.5%"),
        ("延迟", "热调用 p95 <= 8 秒", "热调用 p95 <= 5 秒；冷加载 p95 <= 20 秒"),
        ("隔离", "Worker 与网关分离", "Worker 运行于专用 VM，禁止访问业务内网"),
        ("扩展", "1 个 Worker", "至少 2 个 Worker，可水平增加"),
    ],
    [1900, 3300, 4160],
)

h1("3. 总体架构与请求数据流")
h2("3.1 生产拓扑")
code("""
Internet
   |
   v
[Nginx / TLS / WAF]
   |
   v
[tvbox-proxy Gateway :8080] ---- [Redis :6379]
   |        |                         |-- worker lease / queue
   |        |-- response cache        `-- rate-limit counters
   |
   +------ private network / loopback ------+
                                             |
                      +----------------------+----------------------+
                      |                                             |
              [Redroid Worker A]                           [Redroid Worker B]
              Android :8090                               Android :8090
              DexClassLoader / QuickJS                    DexClassLoader / QuickJS
                      |                                             |
                      +------------- controlled egress -------------+
                                            |
                                      Third-party sources
""")

h2("3.2 请求时序")
number("客户端向 https://proxy.example.com/api/spider/homeContent 发起请求，并携带 API Token。")
number("Nginx 完成 TLS、基础 WAF、请求体大小限制和访问日志。")
number("Gateway 校验请求字段，规范化 URL，计算 spiderFingerprint。")
number("Gateway 检查短期结果缓存；命中则立即返回。")
number("Router 从 Redis 查找已绑定且健康的 Worker；未命中时选择空闲 Worker 并建立租约。")
number("Gateway 调用 Worker 内部接口 /internal/spider/homeContent，并设置 requestId 和硬超时。")
number("Worker 在单一受控执行器中获取/加载 Spider，调用原生方法并返回原始 JSON。")
number("Gateway 校验响应大小和 JSON 基本结构，记录指标，按接口策略缓存后返回客户端。")

h2("3.3 Spider 指纹")
p("指纹用于路由、缓存和日志关联。不得只用 sourceKey，因为不同用户可能使用相同 key 但配置不同。")
code("""
fingerprintInput = canonicalJson({
  "jarUrl": stripMd5Suffix(jarUrl),
  "jarMd5": parsedMd5,
  "api": resolvedAbsoluteApi,
  "extHash": sha256(ext),
  "runtimeVersion": "android-worker-v1"
})
spiderFingerprint = sha256(fingerprintInput)
""")

callout("重要", "ext 可能包含 Token，不得写入普通日志。仅记录 extHash；请求追踪中对 Authorization、Cookie、Token、阿里云盘凭证进行脱敏。", RED)

page_break()

h1("4. Android Worker 详细设计")
h2("4.1 实现策略")
p("在 TVBoxOS-main 中新增独立 application 模块 proxy-worker。该模块不包含电视 UI，只保留 App、crawler、QuickJS、网络和 Spider 所需依赖。第一阶段允许直接复用 app 模块源码；稳定后再抽取 spider-runtime Android Library，避免长期复制。")

h2("4.2 推荐模块结构")
code("""
TVBoxOS-main/
  spider-runtime/                 # 第二阶段抽取的 Android Library
    src/main/java/com/github/catvod/crawler/
    src/main/java/com/github/tvbox/osc/util/js/
    src/main/jniLibs/             # QuickJS 等原生库
  proxy-worker/
    src/main/AndroidManifest.xml
    src/main/java/com/tvbox/worker/
      ProxyApplication.kt
      service/SpiderProxyService.kt
      http/SpiderHttpServer.kt
      http/RequestParser.kt
      runtime/SpiderRuntime.kt
      runtime/RuntimeRegistry.kt
      runtime/CallExecutor.kt
      security/UrlPolicy.kt
      observability/MetricsRegistry.kt
      receiver/BootReceiver.kt
""")

h2("4.3 Android 依赖")
code("""
dependencies {
    implementation project(\":spider-runtime\")
    implementation \"org.nanohttpd:nanohttpd:2.3.1\"
    implementation \"com.google.code.gson:gson:2.10.1\"
    implementation \"com.squareup.okhttp3:okhttp:4.12.0\"
}
""")
p("选择 NanoHTTPD 是为了降低 Android 服务端依赖和启动成本。协议只有 JSON POST/GET，不需要完整 Web 框架。所有业务调用仍通过独立执行器，不能在 NanoHTTPD 请求线程直接运行 Spider。")

h2("4.4 核心类职责")
table(
    ["类", "职责", "关键约束"],
    [
        ("SpiderProxyService", "前台 Service；启动 HTTP Server、心跳和清理任务", "START_STICKY；创建 NotificationChannel；支持 BOOT_COMPLETED"),
        ("SpiderHttpServer", "实现 /health、/ready、/internal/spider/*", "只接受内部 Token；限制 1 MB 请求体"),
        ("RuntimeRegistry", "按 fingerprint 缓存 JarLoader/JsLoader 运行时", "MVP 可限制一个 active runtime；生产按租约固定"),
        ("SpiderRuntime", "路由 JAR 与 JS；执行 Android 原生 Spider 方法", "api 包含 .js/.js? 时使用 JsLoader，否则 JarLoader"),
        ("CallExecutor", "有界线程池、超时、取消和熔断", "默认并发 2，队列 20，单调用 25 秒"),
        ("UrlPolicy", "校验 JAR、JS、ext 和出网 URL", "拒绝 file/content/intent；公共服务拒绝私网和 metadata IP"),
    ],
    [1900, 3900, 3560],
)

h2("4.5 运行时调用")
code("""
fun getSpider(req: SpiderRequest): Spider {
    val api = req.api.trim()
    return if (api.endsWith(".js") || api.contains(".js?")) {
        jsLoader.getSpider(req.sourceKey, api, req.ext.orEmpty(), req.jarUrl.orEmpty())
    } else {
        ensureMainJarLoaded(req.jarUrl)
        jarLoader.getSpider(req.sourceKey, api, req.ext.orEmpty(), req.sourceJar.orEmpty())
    }
}
""")

h2("4.6 并发与状态")
bullet("Android 原始 JarLoader 包含 recentJarKey、main classLoader 和 spiders 全局状态，不适合在同一进程并行切换多个主 JAR。")
bullet("MVP：一个 Worker 同一时间只绑定一个 mainJarFingerprint，调用串行化；不同源的自定义 jar 仍可由该 Worker 缓存。")
bullet("生产：Gateway 按 mainJarFingerprint 分配 Worker 租约，租约默认 30 分钟空闲过期。切换主 JAR 前等待 activeCalls=0，然后 clear/load。")
bullet("每个 Worker 默认 maxConcurrentCalls=2。对已知非线程安全 Spider 可按 fingerprint 配置为 1。")

h2("4.7 前台服务清单")
code("""
<uses-permission android:name="android.permission.INTERNET" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />

<service
    android:name=".service.SpiderProxyService"
    android:exported="false"
    android:foregroundServiceType="dataSync" />

<receiver android:name=".receiver.BootReceiver" android:exported="true">
  <intent-filter>
    <action android:name="android.intent.action.BOOT_COMPLETED" />
  </intent-filter>
</receiver>
""")

page_break()

h1("5. Spring Boot 网关详细设计")
h2("5.1 保留与替换")
table(
    ["能力", "处理方式"],
    [
        ("现有 /api/spider/* Controller", "保留公开契约，内部改为 GatewayFacade。"),
        ("JVM JarLoader / GraalJS", "保留为可配置 fallback，默认 production profile 关闭。"),
        ("请求超时", "保留，并拆分为排队超时 5 秒、Worker 调用 25 秒、总超时 30 秒。"),
        ("缓存", "新增 Redis 结果缓存和 Worker 路由租约。"),
        ("认证与限流", "新增 API Key、配额、并发限制和审计日志。"),
    ],
    [2800, 6560],
)

h2("5.2 新增包结构")
code("""
tvbox-proxy/src/main/java/com/tvbox/proxy/
  gateway/
    GatewayFacade.java
    WorkerClient.java
    WorkerRouter.java
    WorkerRegistry.java
    SpiderFingerprint.java
    ResultCache.java
  security/
    ApiKeyFilter.java
    RequestPolicy.java
    SensitiveValueRedactor.java
  model/
    WorkerCallRequest.java
    WorkerDescriptor.java
    ApiError.java
  controller/
    AdminWorkerController.java
""")

h2("5.3 网关处理伪代码")
code("""
public String execute(SpiderRequest req, SpiderMethod method) {
    requestPolicy.validate(req, method);
    String fingerprint = fingerprint.of(req);
    String cacheKey = cache.key(fingerprint, method, req.methodArguments());
    return cache.get(cacheKey).orElseGet(() -> {
        WorkerLease lease = router.acquire(fingerprint, Duration.ofSeconds(5));
        try {
            String result = workerClient.call(lease.worker(), method, req, Duration.ofSeconds(25));
            responsePolicy.validate(result);
            cache.put(cacheKey, result, cache.ttl(method));
            return result;
        } finally {
            router.release(lease);
        }
    });
}
""")

h2("5.4 错误模型")
table(
    ["HTTP", "code", "场景", "客户端策略"],
    [
        ("400", "INVALID_REQUEST", "字段缺失、URL 非法、响应过大", "修正配置，不重试"),
        ("401", "UNAUTHORIZED", "API Key 缺失或无效", "重新认证"),
        ("429", "RATE_LIMITED", "用户配额或系统并发已满", "按 Retry-After 退避"),
        ("502", "SPIDER_FAILED", "Worker 返回异常或非法 JSON", "可换源；短期重试 1 次"),
        ("503", "NO_WORKER", "无健康 Worker 或队列已满", "指数退避"),
        ("504", "SPIDER_TIMEOUT", "Spider 调用超过总超时", "不要立即连续重试"),
    ],
    [900, 1900, 3600, 2960],
)

h2("5.5 兼容现有 iOS")
p("iOS 的 SourceService 继续发送 jarUrl、sourceKey、api、ext 和方法参数。生产环境只需要把 spider_proxy_url 改为 HTTPS 网关地址。建议在下一版增加 X-API-Key，并把密钥存储在 Keychain，而不是 UserDefaults。")

h1("6. 接口、状态与缓存设计")
h2("6.1 外部接口")
table(
    ["方法", "路径", "缓存建议"],
    [
        ("POST", "/api/spider/homeContent", "60-300 秒"),
        ("POST", "/api/spider/homeVideoContent", "60-300 秒"),
        ("POST", "/api/spider/categoryContent", "30-120 秒；键包含 tid/pg/filter/extend"),
        ("POST", "/api/spider/detailContent", "120-600 秒；键包含 ids"),
        ("POST", "/api/spider/searchContent", "15-60 秒；键包含 keyword/quick"),
        ("POST", "/api/spider/playerContent", "0-30 秒；默认不缓存含临时签名 URL 的结果"),
        ("GET", "/actuator/health", "不缓存"),
    ],
    [1000, 4100, 4260],
)

h2("6.2 Worker 内部请求")
code("""
POST /internal/spider/homeContent
X-Worker-Token: <internal-secret>
Content-Type: application/json

{
  "requestId": "01J...",
  "fingerprint": "sha256...",
  "jarUrl": "https://example/spider.jar;md5;...",
  "sourceKey": "csp_example",
  "api": "csp_Example",
  "ext": "...",
  "filter": false
}
""")

h2("6.3 Worker 状态机")
code("""
STARTING -> READY -> LEASED -> READY
    |         |         |
    |         |         +-> DRAINING -> READY/RESTARTING
    |         +------------> UNHEALTHY -> RESTARTING
    +----------------------> UNHEALTHY
""")
bullet("READY：HTTP 可用、Android 主线程存活、执行器队列未满。")
bullet("LEASED：已绑定 fingerprint，可继续处理同一指纹请求。")
bullet("DRAINING：停止接收新请求，等待 activeCalls 归零。")
bullet("UNHEALTHY：连续 3 次心跳失败、OOM、ANR 或执行器卡死。")

h2("6.4 Redis 键")
code("""
worker:{workerId}                 HASH status, endpoint, fingerprint, active, lastSeen
lease:{fingerprint}               STRING workerId, TTL 1800s
lock:lease:{fingerprint}          distributed lock, TTL 10s
result:{method}:{requestHash}     cached Spider JSON
rate:{apiKey}:{minuteBucket}      request counter
concurrency:{apiKey}              active request counter
""")

page_break()

h1("7. 服务器与 Redroid 部署方案")
h2("7.1 推荐资源")
table(
    ["环境", "CPU / 内存", "Worker", "用途"],
    [
        ("开发验证", "4 vCPU / 8 GB", "1", "功能闭环，不承诺高可用"),
        ("小规模生产", "8 vCPU / 16 GB", "2-3", "约 20-50 并发客户端，Spider 并发受控"),
        ("扩展生产", "网关与 Worker 节点分离", "每节点 2-4", "按调用延迟和内存实测扩容"),
    ],
    [1900, 2500, 1600, 3360],
)
p("以上是初始容量基线，不是承诺值。每个 Redroid 实例预留约 1.5-2 GB 内存和 1-2 vCPU，最终以目标源集压测为准。")

h2("7.2 主机前置条件")
number("准备 Ubuntu 22.04/24.04 LTS 独立服务器或支持嵌套虚拟化的云主机。")
number("确认 /dev/kvm 可用，并安装 Docker Engine、Compose Plugin、adb、Nginx。")
number("确认内核支持 binder；Redroid 安装方式以所选镜像版本官方说明为准。")
number("为 Android Worker 使用单独 VM/节点；公共服务不要在核心数据库宿主机上运行 privileged Redroid。")

code("""
test -e /dev/kvm && echo KVM_OK
docker version
docker compose version
adb version
""")

h2("7.3 启动 Redroid Worker")
code("""
docker run -d --name tvbox-redroid-01 \\
  --restart unless-stopped \\
  --privileged \\
  -v /srv/tvbox/redroid-01/data:/data \\
  -p 127.0.0.1:15551:5555 \\
  -p 127.0.0.1:18091:8090 \\
  redroid/redroid:12.0.0-latest \\
  androidboot.redroid_gpu_mode=guest

adb connect 127.0.0.1:15551
adb -s 127.0.0.1:15551 install -r tvbox-proxy-worker.apk
adb -s 127.0.0.1:15551 shell am start-foreground-service \\
  -n com.tvbox.worker/.service.SpiderProxyService
curl -fsS http://127.0.0.1:18091/health
""")
callout("版本固定", "部署前必须将 redroid 镜像从 latest 改为经过验收的不可变 digest，并固定 Android API 级别。升级时滚动创建新 Worker，不要原地覆盖全部实例。", GOLD)

h2("7.4 Gateway 与 Redis Compose")
code("""
services:
  redis:
    image: redis:7.4-alpine
    command: ["redis-server", "--appendonly", "yes", "--maxmemory", "512mb",
              "--maxmemory-policy", "allkeys-lru"]
    volumes: ["redis-data:/data"]
    restart: unless-stopped

  gateway:
    image: registry.example.com/tvbox-proxy:${TVBOX_VERSION}
    ports: ["127.0.0.1:18080:8080"]
    environment:
      SPRING_PROFILES_ACTIVE: production
      REDIS_URL: redis://redis:6379
      TVBOX_WORKERS: http://host.docker.internal:18091,http://host.docker.internal:18092
      WORKER_TOKEN_FILE: /run/secrets/worker_token
    extra_hosts: ["host.docker.internal:host-gateway"]
    secrets: [worker_token]
    restart: unless-stopped
""")

h2("7.5 Nginx")
code("""
server {
    listen 443 ssl http2;
    server_name proxy.example.com;
    client_max_body_size 1m;

    location /api/ {
        proxy_pass http://127.0.0.1:18080;
        proxy_connect_timeout 3s;
        proxy_read_timeout 35s;
        proxy_send_timeout 10s;
        limit_req zone=tvbox_api burst=20 nodelay;
        proxy_set_header X-Request-ID $request_id;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
    }

    location /actuator/health {
        proxy_pass http://127.0.0.1:18080;
    }
}
""")

h1("8. 安全隔离与公共服务防护")
h2("8.1 威胁模型")
p("JAR、DEX 和 JS Spider 都是远程代码。攻击者可以提交恶意 URL，尝试读取设备数据、扫描内网、消耗 CPU/内存、下载大文件、建立长连接或利用 Android/Redroid 漏洞。因此 Android Worker 必须视为不可信执行环境。")

h2("8.2 必须实施的控制")
table(
    ["层", "控制"],
    [
        ("公网", "TLS、API Key、按用户限流、请求体 1 MB、禁止匿名管理接口。"),
        ("Gateway", "URL scheme 白名单；DNS 解析后拒绝 RFC1918、loopback、link-local、metadata 地址；响应上限 5 MB。"),
        ("Worker", "专用 VM、最小持久卷、内部 Token、无宿主机目录挂载、禁止访问 Docker Socket。"),
        ("网络", "Worker 仅允许 DNS、HTTP/HTTPS 出网；禁止访问业务 VPC、云 metadata 169.254.169.254 和宿主机管理端口。"),
        ("资源", "cgroup CPU/内存/PID 限制；调用超时；队列上限；大文件下载限制。"),
        ("供应链", "固定镜像 digest、APK 签名、SBOM、依赖扫描、定期 Android 安全补丁。"),
        ("数据", "Token 加密存储；日志脱敏；租户间缓存键包含 apiKey/tenantId 或明确标记可共享。"),
    ],
    [1500, 7860],
)

h2("8.3 URL 策略")
bullet("允许 http/https；拒绝 file、content、intent、javascript、ftp、jar 等 scheme。")
bullet("解析域名后检查所有 A/AAAA 记录；任一命中内网/环回/link-local 时拒绝。每次重定向后重新检查。")
bullet("默认 JAR/JS 仅允许管理员维护的域名白名单。需要开放用户自定义源时，使用独立高风险 Worker 池。")
bullet("限制单次下载 20 MB，解压后总大小 100 MB，重定向不超过 5 次。")

h2("8.4 鉴权与配额")
code("""
X-API-Key: tvb_live_<random-32-bytes>

默认套餐：
- 60 requests/minute/user
- 4 concurrent requests/user
- 2 search requests/second/user
- 每日 20,000 次调用上限
""")
p("API Key 只存哈希，管理端显示一次。Worker Token 与用户 API Key 分离，并通过 Docker Secret 或只读文件注入。")

page_break()

h1("9. 可观测性、容量与高可用")
h2("9.1 指标")
table(
    ["指标", "标签", "告警建议"],
    [
        ("spider_requests_total", "method, sourceClass, status", "5 分钟错误率 > 10%"),
        ("spider_duration_seconds", "method, workerId, cold", "p95 > 15 秒持续 10 分钟"),
        ("worker_active_calls", "workerId", "持续达到上限 15 分钟"),
        ("worker_queue_depth", "workerId", "队列 > 10 持续 5 分钟"),
        ("worker_heartbeat_age_seconds", "workerId", "> 30 秒"),
        ("spider_cache_hit_ratio", "method", "低于基线 30%"),
        ("android_process_rss_bytes", "workerId", "> 80% 内存限制"),
        ("worker_restart_total", "reason", "单 Worker 1 小时 > 3 次"),
    ],
    [2900, 3000, 3460],
)

h2("9.2 日志字段")
code("""
timestamp, level, requestId, tenantIdHash, method,
sourceKeyHash, spiderFingerprintPrefix, workerId,
coldLoad, queueMs, executeMs, statusCode, errorCode,
responseBytes, retryCount
""")

h2("9.3 健康检查")
bullet("/health：HTTP 进程存活即可，供 Docker 判断。")
bullet("/ready：执行器可提交任务、队列未满、Android 主线程响应、磁盘空间充足。")
bullet("/internal/admin/self-test：执行内置无网络 Spider，验证 Dex/QuickJS 基础链路；仅管理网络可访问。")

h2("9.4 高可用策略")
number("至少部署 2 个 Android Worker，分布在同一专用节点的不同实例；更高要求时跨节点。")
number("Gateway 无状态部署 2 副本；Redis 使用持久化和定期备份，或托管 Redis。")
number("Worker 心跳失败后立即停止新流量；进行一次幂等重试到另一 Worker。playerContent 默认不自动重试超过一次。")
number("Worker 每 24 小时滚动重启，或当 RSS/失败率超过阈值时排空重启。")

h2("9.5 容量计算")
code("""
requiredConcurrency = peakRps * p95ExecutionSeconds
requiredWorkers = ceil(requiredConcurrency / maxConcurrentCallsPerWorker / targetUtilization)

示例：峰值 1.0 RPS，p95 4 秒，每 Worker 并发 2，目标利用率 60%
requiredWorkers = ceil(1.0 * 4 / 2 / 0.6) = 4
""")
p("Spider 请求延迟分布通常长尾明显，不能仅按平均值规划。先用真实源集压测，再决定 maxConcurrentCalls 和 Worker 数量。")

h1("10. 分阶段实施计划")
h2("阶段 0：工程基线与风险验证（1-2 工程日）")
number("锁定 TVBoxOS-main 提交版本、Android API 级别和 Redroid 镜像 digest。")
number("选择 10-20 个回归源，覆盖普通 JAR、DEX、JS、Room/SharedPreferences、Token 和 proxyInvoke。")
number("在单 Redroid 中手工安装原 TVBoxOS APK，确认网络、DexClassLoader 和 QuickJS 正常。")
p("退出条件：至少一个当前 JVM 失败源在 Redroid 中原生运行成功；服务器具备 KVM/Redroid 条件。")

h2("阶段 1：单 Worker MVP（3-5 工程日）")
number("新增 proxy-worker 模块、前台 Service 和 NanoHTTPD。")
number("实现 health、ready、home/category/detail/search/player 和 clear。")
number("直接复用 JarLoader、JsLoader、SpiderJS；调用全部进入有界执行器。")
number("Gateway 增加单 WorkerClient，production profile 转发到 Android。")
number("完成真实源端到端回归。")
p("退出条件：iOS 只修改代理 URL 后可完成首页到播放全链路；连续运行 24 小时无卡死。")

h2("阶段 2：公共服务安全化（4-6 工程日）")
number("加入 API Key、配额、日志脱敏、URL 策略、响应大小限制和 Nginx TLS。")
number("Worker 迁移到专用 VM，配置出网 ACL 和资源限制。")
number("实现管理 API：注册、排空、重启、查看租约。")
number("建立 Prometheus/Grafana 指标和基础告警。")
p("退出条件：通过 SSRF、超时、超大 JAR、恶意重定向和并发压测。")

h2("阶段 3：多 Worker 与生产发布（4-7 工程日）")
number("引入 Redis WorkerRegistry、fingerprint 租约和粘性路由。")
number("部署 2 个以上 Worker，验证故障转移和滚动升级。")
number("建立灰度、回滚、备份和运维 Runbook。")
number("开放给小批量用户，观察一周再扩大配额。")

h2("人员分工")
table(
    ["角色", "主要交付"],
    [
        ("Android", "proxy-worker、运行时调用、Service、APK、Worker 自检"),
        ("后端", "GatewayFacade、WorkerClient/Router、认证、缓存、错误模型"),
        ("DevOps", "Redroid、网络隔离、Nginx、Redis、监控、发布脚本"),
        ("iOS", "HTTPS 代理地址、API Key Keychain、错误提示与重试策略"),
        ("安全", "威胁评审、SSRF/供应链/容器隔离验收"),
    ],
    [1800, 7560],
)

page_break()

h1("11. 测试、验收、发布与回滚")
h2("11.1 测试分层")
table(
    ["层级", "测试内容", "通过标准"],
    [
        ("单元", "指纹、URL 策略、脱敏、缓存键、错误映射", "关键分支覆盖；无明文 Token 日志"),
        ("Worker 集成", "内置 Spider + 本地 HTTP fixture", "六类 Spider 方法返回契约正确"),
        ("真实源回归", "准入源集首页/分类/详情/搜索/播放", "生产目标成功率达标"),
        ("故障", "Worker kill、网络断开、超时、OOM、Redis 不可用", "网关快速失败/有限重试，无请求雪崩"),
        ("安全", "SSRF、恶意重定向、超大文件、Zip Bomb、非法 scheme", "全部被拒绝或隔离"),
        ("负载", "冷/热缓存、长尾源、20-100 模拟客户端", "p95、错误率、内存满足基线"),
    ],
    [1500, 4200, 3660],
)

h2("11.2 最小验收命令")
code("""
# 1. Worker 健康
curl -fsS http://127.0.0.1:18091/health
curl -fsS http://127.0.0.1:18091/ready

# 2. Gateway 健康
curl -fsS https://proxy.example.com/actuator/health

# 3. JS Spider 首页
curl -fsS --max-time 35 -X POST \\
  https://proxy.example.com/api/spider/homeContent \\
  -H 'Content-Type: application/json' \\
  -H 'X-API-Key: <test-key>' \\
  --data @fixtures/js-home.json

# 4. JAR Spider 首页、分类、详情、播放
./scripts/run-regression-suite.sh fixtures/approved-sources.json
""")

h2("11.3 发布策略")
number("构建并签名 Worker APK，生成 SHA-256 和 SBOM。")
number("创建新 Redroid 实例，安装新 APK，通过 self-test 和回归套件。")
number("将新 Worker 标记 READY，仅导入 10% 新租约。")
number("观察错误率、p95 和内存至少 30 分钟，再逐步提高。")
number("旧 Worker 进入 DRAINING，activeCalls=0 后停止，但保留数据卷 24 小时。")

h2("11.4 回滚")
bullet("Gateway 回滚：切回上一镜像版本；外部接口不变。")
bullet("Worker 回滚：将新 Worker 标记 DRAINING，恢复旧 Worker/旧 APK。")
bullet("运行时回滚：production profile 临时启用 JVM fallback，仅限明确兼容的白名单源。")
bullet("Redis 故障：Gateway 使用静态 Worker 列表并关闭共享结果缓存，避免服务完全不可用。")

h1("附录 A：实施目录与首批文件")
table(
    ["仓库", "首批新增/修改文件"],
    [
        ("TVBoxOS-main", "settings.gradle；proxy-worker/build.gradle；AndroidManifest.xml；SpiderProxyService；SpiderHttpServer；SpiderRuntime；BootReceiver"),
        ("tvbox-proxy", "GatewayFacade；WorkerClient；WorkerRouter；SpiderFingerprint；ApiKeyFilter；RequestPolicy；application-production.yml"),
        ("TVBox-iOS", "SourceService；Settings/Keychain；代理错误展示；环境配置"),
        ("infra", "redroid-worker.sh；docker-compose.production.yml；nginx.conf；Prometheus rules；Grafana dashboard"),
    ],
    [1800, 7560],
)

h1("附录 B：生产配置基线")
code("""
tvbox:
  execution-mode: android-worker
  worker:
    endpoints:
      - http://host.docker.internal:18091
      - http://host.docker.internal:18092
    connect-timeout: 3s
    call-timeout: 25s
    total-timeout: 30s
    lease-ttl: 30m
  request:
    max-body-bytes: 1048576
    max-response-bytes: 5242880
    max-download-bytes: 20971520
  cache:
    home-ttl: 120s
    category-ttl: 60s
    detail-ttl: 300s
    search-ttl: 30s
""")

h1("附录 C：上线前检查清单")
for item in [
    "Redroid 镜像已固定 digest，Worker APK 已签名并记录 SHA-256。",
    "公网只开放 443；8090、5555、Redis 和 Actuator 管理端口不暴露公网。",
    "Worker 位于专用 VM/节点，无法访问数据库/VPC/metadata。",
    "API Key、Worker Token、Redis 密码均通过 Secret 注入，日志中已脱敏。",
    "真实源回归、故障注入、SSRF、超时和并发压测已通过。",
    "Grafana、告警、日志检索、Worker 排空和滚动重启命令可用。",
    "已完成灰度与回滚演练，上一版本镜像和 APK 可立即恢复。",
    "已确认第三方内容源使用与服务提供符合适用法律、许可和平台规则。",
]:
    bullet("[ ] " + item)

h1("附录 D：最终验收矩阵")
table(
    ["编号", "验收项", "阻断上线"],
    [
        ("A-01", "JAR/DEX/JS 三类源均可完成 home -> category -> detail -> player", "是"),
        ("A-02", "同一源热调用无需重复加载 Dex/JS", "是"),
        ("A-03", "Worker 故障后 30 秒内摘除，幂等请求可切换", "是"),
        ("A-04", "恶意 URL 无法访问内网、metadata 和宿主机管理端口", "是"),
        ("A-05", "日志中无 ext、Token、Cookie、Authorization 明文", "是"),
        ("A-06", "达到目标 p95、错误率和内存水位", "是"),
        ("A-07", "iOS 仅调整代理地址/API Key 即可使用", "是"),
        ("A-08", "可在 15 分钟内回滚 Gateway 和 Worker", "是"),
    ],
    [900, 7060, 1400],
)

callout("实施起点", "先执行阶段 0 和阶段 1：新增 proxy-worker，单 Redroid 暴露内部 8090，并让现有 Spring Boot 转发。只有单 Worker 闭环稳定后，再加入 Redis 路由和公共用户能力。", GREEN)

# Keep headings with following content and avoid widows where possible.
for para in doc.paragraphs:
    para.paragraph_format.widow_control = True

doc.core_properties.title = "TVBox Android Spider Proxy 面向公网多用户的部署实施设计"
doc.core_properties.subject = "Android 原生 Spider 执行节点与 Spring Boot 网关生产方案"
doc.core_properties.author = "TVBox Engineering"
doc.core_properties.keywords = "TVBox, Android, Spider, Redroid, Spring Boot, deployment"
doc.save(OUT)
print(OUT)
