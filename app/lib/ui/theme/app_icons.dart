import 'dsh_glyphs.dart';

/// 图标词汇:**Phosphor Regular**(1.5 描边、圆端、几何),选中 / 点亮 / 开启态用同一
/// 骨架的 **Fill**。规范见 `docs/design/polish-guide.md` §1。
///
/// - 按**角色**命名,不按图形命名:同一个图形可以担几个角色(`regenerate` 和 `refresh`
///   都是顺时针箭头),一个角色只有一个图形。业务代码只写 `AppIcons.xxx`,不写
///   `Icons.*`,也不写 `WorkspacePilotGlyphs.*`。换图形改这里一行;换整套只重生成 [WorkspacePilotGlyphs]。
/// - 字形来自自建子集字体 `assets/fonts/WorkspacePilotIcons.ttf`。Phosphor 在网格里留白比
///   Material 多,字体里已统一放大 10%,所以同一个 `size:` 和 Material 图标占同样
///   的格子、同样的视觉大小。颜色和尺寸走 `IconTheme` / `WorkspacePilotColors`。
/// - 新增角色:在下面加一行 `static const foo = WorkspacePilotGlyphs.barBaz;`(Phosphor 名的
///   驼峰,`…Fill` 取 Fill),然后在 `app/` 下运行 `python3 tool/make_icon_font.py`。
abstract final class AppIcons {
  // ── 导航与外壳 ──────────────────────────────────────────────
  static const back = WorkspacePilotGlyphs.arrowLeft;
  static const forward = WorkspacePilotGlyphs.arrowRight;
  static const close = WorkspacePilotGlyphs.x;
  static const menu = WorkspacePilotGlyphs.list;
  static const more = WorkspacePilotGlyphs.dotsThree;

  /// 系统「⋮」菜单(只在引导里指给用户看)。
  static const moreVertical = WorkspacePilotGlyphs.dotsThreeVertical;

  /// 行尾「进入」、面包屑分隔。
  static const disclosure = WorkspacePilotGlyphs.caretRight;
  static const expand = WorkspacePilotGlyphs.caretDown;
  static const collapse = WorkspacePilotGlyphs.caretUp;

  /// 可切换的选择器:主机、工作区、余额。
  static const dropdown = WorkspacePilotGlyphs.caretUpDown;
  static const openExternal = WorkspacePilotGlyphs.arrowSquareOut;
  static const openLink = WorkspacePilotGlyphs.arrowUpRight;
  static const openWith = WorkspacePilotGlyphs.dotsNine;
  static const allFeatures = WorkspacePilotGlyphs.dotsNine;
  static const browser = WorkspacePilotGlyphs.browser;
  static const scrollToBottom = WorkspacePilotGlyphs.arrowDown;
  static const scrollToTop = WorkspacePilotGlyphs.arrowUp;
  static const sidebar = WorkspacePilotGlyphs.sidebarSimpleRight;
  static const dragHandle = WorkspacePilotGlyphs.dotsSixVertical;
  static const swap = WorkspacePilotGlyphs.arrowsLeftRight;

  /// 终端方向键、补全面板里的回车提示。
  static const keyUp = WorkspacePilotGlyphs.caretUp;
  static const keyDown = WorkspacePilotGlyphs.caretDown;
  static const keyLeft = WorkspacePilotGlyphs.caretLeft;
  static const keyRight = WorkspacePilotGlyphs.caretRight;
  static const enterKey = WorkspacePilotGlyphs.arrowElbowDownLeft;

  /// 翻页(插件轮播):上一页 / 下一页。上一页在从右往左的语言里要镜像着画。
  static const pagePrevious = WorkspacePilotGlyphs.caretLeft;
  static const pageNext = WorkspacePilotGlyphs.caretRight;

  // ── 输入框 ──────────────────────────────────────────────────
  static const send = WorkspacePilotGlyphs.arrowUp;

  /// 输入框圆键里的停止(生成、语音):实心方块。
  static const stopGenerating = WorkspacePilotGlyphs.stopFill;
  static const voice = WorkspacePilotGlyphs.microphone;

  /// 插话:本轮中途送进去。
  static const steer = WorkspacePilotGlyphs.arrowElbowDownRight;

  /// 排队:本轮结束后发送。
  static const queued = WorkspacePilotGlyphs.clock;

  /// 打断:停掉本轮再发。
  static const interrupt = WorkspacePilotGlyphs.stopCircle;
  static const camera = WorkspacePilotGlyphs.camera;
  static const gallery = WorkspacePilotGlyphs.images;
  static const files = WorkspacePilotGlyphs.folderOpen;
  static const addImage = WorkspacePilotGlyphs.image;

  /// 「传文件到电脑」 (Remote workspace upload).
  static const uploadToHost = WorkspacePilotGlyphs.boxArrowUp;

  // ── 消息操作 ────────────────────────────────────────────────
  static const copy = WorkspacePilotGlyphs.copy;
  static const quote = WorkspacePilotGlyphs.quotes;
  static const share = WorkspacePilotGlyphs.export;
  static const qrCode = WorkspacePilotGlyphs.qrCode;
  static const shareImage = WorkspacePilotGlyphs.image;

  /// 分享面板的另两个去向:文件、文字。
  static const shareFile = WorkspacePilotGlyphs.fileText;
  static const shareText = WorkspacePilotGlyphs.textAlignLeft;

  /// 刚生成的链接上的「停止分享」。
  static const stopSharing = WorkspacePilotGlyphs.linkBreak;

  /// 分享出去的内容已隐藏密钥和个人路径。
  static const redacted = WorkspacePilotGlyphs.shieldCheck;

  static const selectText = WorkspacePilotGlyphs.textT;
  static const fork = WorkspacePilotGlyphs.gitFork;
  static const regenerate = WorkspacePilotGlyphs.arrowClockwise;
  static const edit = WorkspacePilotGlyphs.pencilSimple;
  static const reply = WorkspacePilotGlyphs.arrowBendUpLeft;

  /// 代码、diff 的自动换行开关。
  static const wrapLines = WorkspacePilotGlyphs.textWrap;
  static const save = WorkspacePilotGlyphs.downloadSimple;
  static const preview = WorkspacePilotGlyphs.eye;

  /// An SVG preview's backdrop: light, dark, checkered.
  static const previewBackdrop = WorkspacePilotGlyphs.circleHalf;
  static const skipBack = WorkspacePilotGlyphs.arrowCounterClockwise;
  static const skipForward = WorkspacePilotGlyphs.arrowClockwise;

  /// 操作完成的回执:已复制、已保存。
  static const done = WorkspacePilotGlyphs.check;

  // ── 通用操作 ────────────────────────────────────────────────
  static const add = WorkspacePilotGlyphs.plus;

  /// 输入框尾部的「添加这一项」。
  static const addEntry = WorkspacePilotGlyphs.plusCircleFill;
  static const increment = WorkspacePilotGlyphs.plus;
  static const decrement = WorkspacePilotGlyphs.minus;
  static const remove = WorkspacePilotGlyphs.minusCircle;
  static const rename = WorkspacePilotGlyphs.pencilSimpleLine;
  static const delete = WorkspacePilotGlyphs.trash;

  /// 文件已被删掉的占位。
  static const deleted = WorkspacePilotGlyphs.trash;

  /// 清空输入框。
  static const clear = WorkspacePilotGlyphs.xCircleFill;
  static const clearAll = WorkspacePilotGlyphs.broom;
  static const paste = WorkspacePilotGlyphs.clipboard;
  static const download = WorkspacePilotGlyphs.downloadSimple;
  static const refresh = WorkspacePilotGlyphs.arrowClockwise;
  static const retry = WorkspacePilotGlyphs.arrowClockwise;
  static const restart = WorkspacePilotGlyphs.arrowCounterClockwise;
  static const search = WorkspacePilotGlyphs.magnifyingGlass;
  static const configure = WorkspacePilotGlyphs.slidersHorizontal;
  static const settings = WorkspacePilotGlyphs.gearSix;
  static const link = WorkspacePilotGlyphs.link;
  static const showSecret = WorkspacePilotGlyphs.eye;
  static const hideSecret = WorkspacePilotGlyphs.eyeSlash;
  static const newChat = WorkspacePilotGlyphs.notePencil;
  static const newFolder = WorkspacePilotGlyphs.folderPlus;
  static const newPost = WorkspacePilotGlyphs.notePencil;
  static const moveToFolder = WorkspacePilotGlyphs.folderArrowRight;
  static const multiSelect = WorkspacePilotGlyphs.checkCircle;
  static const archive = WorkspacePilotGlyphs.archive;
  static const unarchive = WorkspacePilotGlyphs.boxArrowUp;
  static const exportLog = WorkspacePilotGlyphs.archive;
  static const pin = WorkspacePilotGlyphs.pushPin;
  static const pinActive = WorkspacePilotGlyphs.pushPinFill;
  static const logout = WorkspacePilotGlyphs.signOut;
  static const power = WorkspacePilotGlyphs.power;

  /// 行、胶囊里的启动 / 暂停 / 停止:和别的操作一样用描边。
  static const play = WorkspacePilotGlyphs.play;
  static const pause = WorkspacePilotGlyphs.pause;
  static const stop = WorkspacePilotGlyphs.stop;

  /// 回放的播放键:媒体控件按惯例用实心。
  static const mediaPlay = WorkspacePilotGlyphs.playFill;
  static const mediaPause = WorkspacePilotGlyphs.pauseFill;

  /// 回放播完后从头再放。
  static const replay = WorkspacePilotGlyphs.arrowCounterClockwise;

  /// 回放页的「全文」。
  static const fullText = WorkspacePilotGlyphs.article;
  static const enterPath = WorkspacePilotGlyphs.cursorText;
  static const viewConfig = WorkspacePilotGlyphs.fileText;

  /// 拿一条要在终端里跑的命令。
  static const command = WorkspacePilotGlyphs.terminalWindow;
  static const fetchModels = WorkspacePilotGlyphs.cloudArrowDown;
  static const testConnection = WorkspacePilotGlyphs.broadcast;
  static const markAllRead = WorkspacePilotGlyphs.checks;
  static const manageFolders = WorkspacePilotGlyphs.arrowsDownUp;

  /// /compact:压缩上下文。
  static const compact = WorkspacePilotGlyphs.arrowsInLineVertical;

  /// 完成后把思考与工具调用收成一行。
  static const foldTurns = WorkspacePilotGlyphs.arrowsInLineVertical;

  // ── 选择与开关(选中 / 开启态用 Fill)──────────────────────
  /// 列表里当前选中的那一项。
  static const selected = WorkspacePilotGlyphs.check;
  static const allowed = WorkspacePilotGlyphs.check;
  static const radioOn = WorkspacePilotGlyphs.checkCircleFill;
  static const radioOff = WorkspacePilotGlyphs.circle;
  static const checkboxOn = WorkspacePilotGlyphs.checkSquareFill;
  static const checkboxOff = WorkspacePilotGlyphs.square;
  static const isDefault = WorkspacePilotGlyphs.checkCircleFill;
  static const setDefault = WorkspacePilotGlyphs.checkCircle;
  static const favorite = WorkspacePilotGlyphs.star;
  static const favoriteActive = WorkspacePilotGlyphs.starFill;
  static const bookmark = WorkspacePilotGlyphs.bookmarkSimple;
  static const bookmarkActive = WorkspacePilotGlyphs.bookmarkSimpleFill;
  static const postLike = WorkspacePilotGlyphs.heart;
  static const postLikeActive = WorkspacePilotGlyphs.heartFill;
  static const notifications = WorkspacePilotGlyphs.bell;
  static const notificationsOn = WorkspacePilotGlyphs.bellFill;
  static const notificationsOff = WorkspacePilotGlyphs.bellSlash;

  // ── 状态 ────────────────────────────────────────────────────
  static const success = WorkspacePilotGlyphs.checkCircleFill;
  static const completed = WorkspacePilotGlyphs.checkCircle;
  static const error = WorkspacePilotGlyphs.warningCircle;
  static const warning = WorkspacePilotGlyphs.warning;
  static const info = WorkspacePilotGlyphs.info;
  static const question = WorkspacePilotGlyphs.question;
  static const attention = WorkspacePilotGlyphs.exclamationMark;
  static const caution = WorkspacePilotGlyphs.warningOctagon;

  /// 工具调用等的失败叉(配危险色)。
  static const failed = WorkspacePilotGlyphs.x;
  static const stopped = WorkspacePilotGlyphs.stopCircle;
  static const paused = WorkspacePilotGlyphs.pauseCircle;
  static const blocked = WorkspacePilotGlyphs.prohibit;
  static const pending = WorkspacePilotGlyphs.circle;
  static const inProgress = WorkspacePilotGlyphs.radioButton;
  static const stepFailed = WorkspacePilotGlyphs.xCircleFill;
  static const stepSkipped = WorkspacePilotGlyphs.minusCircle;
  static const loading = WorkspacePilotGlyphs.hourglass;
  static const waiting = WorkspacePilotGlyphs.hourglassHigh;
  static const running = WorkspacePilotGlyphs.lightning;
  static const cannotDisplay = WorkspacePilotGlyphs.prohibit;
  static const empty = WorkspacePilotGlyphs.tray;
  static const toConfirm = WorkspacePilotGlyphs.checkCircle;
  static const allRead = WorkspacePilotGlyphs.checks;
  static const outputLimit = WorkspacePilotGlyphs.textAlignLeft;
  static const imageBroken = WorkspacePilotGlyphs.imageBroken;
  static const noResults = WorkspacePilotGlyphs.magnifyingGlassX;
  static const noMatches = WorkspacePilotGlyphs.funnelX;
  static const noFolder = WorkspacePilotGlyphs.folderSlash;

  /// 主机或版本不支持这项能力。
  static const unsupported = WorkspacePilotGlyphs.puzzlePieceSlash;
  static const taskBlocked = WorkspacePilotGlyphs.lockSimple;

  // ── 连接、主机与引擎 ────────────────────────────────────────
  static const offline = WorkspacePilotGlyphs.cloudSlash;
  static const disconnected = WorkspacePilotGlyphs.linkBreak;
  static const reconnecting = WorkspacePilotGlyphs.arrowsClockwise;
  static const engine = WorkspacePilotGlyphs.cpu;
  static const engineStarting = WorkspacePilotGlyphs.lightning;
  static const autoSwitch = WorkspacePilotGlyphs.arrowsClockwise;
  static const cloud = WorkspacePilotGlyphs.cloud;
  static const computer = WorkspacePilotGlyphs.laptop;
  static const thisPhone = WorkspacePilotGlyphs.deviceMobile;
  static const sshHost = WorkspacePilotGlyphs.terminalWindow;
  static const remoteHost = WorkspacePilotGlyphs.devices;
  static const remoteHosts = WorkspacePilotGlyphs.devices;
  static const webConsole = WorkspacePilotGlyphs.globe;
  static const checkUpdate = WorkspacePilotGlyphs.arrowCircleUp;
  static const autoUpdate = WorkspacePilotGlyphs.clockClockwise;

  // ── 安全与权限 ──────────────────────────────────────────────
  static const lock = WorkspacePilotGlyphs.lockSimple;
  static const lockActive = WorkspacePilotGlyphs.lockSimpleFill;
  static const unlock = WorkspacePilotGlyphs.lockSimpleOpen;

  /// 凭据只留在本机。
  static const localOnly = WorkspacePilotGlyphs.lockKey;
  static const approval = WorkspacePilotGlyphs.shieldWarning;
  static const securityWarning = WorkspacePilotGlyphs.shieldWarning;
  static const permissions = WorkspacePilotGlyphs.shield;
  static const safeMode = WorkspacePilotGlyphs.shieldPlus;
  static const verified = WorkspacePilotGlyphs.shieldCheck;
  static const fingerprint = WorkspacePilotGlyphs.fingerprint;
  static const apiKey = WorkspacePilotGlyphs.key;
  static const noApiKey = WorkspacePilotGlyphs.keySlash;
  static const autoApprove = WorkspacePilotGlyphs.checks;

  // ── 文件与内容 ──────────────────────────────────────────────
  static const folder = WorkspacePilotGlyphs.folder;

  /// 带分组色的实心文件夹(抽屉文件夹、文件列表)。
  static const folderMark = WorkspacePilotGlyphs.folderFill;
  static const folderOpen = WorkspacePilotGlyphs.folderOpen;
  static const workspace = WorkspacePilotGlyphs.folder;
  static const workspaceGroup = WorkspacePilotGlyphs.folders;
  static const defaultFolder = WorkspacePilotGlyphs.folderStar;
  static const sharedStorage = WorkspacePilotGlyphs.folderUser;
  static const home = WorkspacePilotGlyphs.house;
  static const phoneStorage = WorkspacePilotGlyphs.deviceMobile;
  static const downloads = WorkspacePilotGlyphs.downloadSimple;
  static const document = WorkspacePilotGlyphs.fileText;
  static const instructions = WorkspacePilotGlyphs.fileText;
  static const file = WorkspacePilotGlyphs.file;
  static const fileNew = WorkspacePilotGlyphs.filePlus;
  static const diff = WorkspacePilotGlyphs.gitDiff;

  /// 工作区分支的 PR（侧栏信息）：开着、草稿、已关闭用它，靠颜色分；已合并用
  /// [pullRequestMerged]。
  static const pullRequest = WorkspacePilotGlyphs.gitPullRequest;
  static const pullRequestMerged = WorkspacePilotGlyphs.gitMerge;
  static const pdf = WorkspacePilotGlyphs.filePdf;
  static const image = WorkspacePilotGlyphs.image;
  static const videoFile = WorkspacePilotGlyphs.fileVideo;
  static const video = WorkspacePilotGlyphs.filmStrip;
  static const audioFile = WorkspacePilotGlyphs.fileAudio;
  static const audio = WorkspacePilotGlyphs.musicNote;
  static const zip = WorkspacePilotGlyphs.fileZip;
  static const slides = WorkspacePilotGlyphs.slideshow;
  static const spreadsheet = WorkspacePilotGlyphs.table;
  static const article = WorkspacePilotGlyphs.article;
  static const plainText = WorkspacePilotGlyphs.textAlignLeft;
  static const summary = WorkspacePilotGlyphs.textAlignLeft;
  static const code = WorkspacePilotGlyphs.code;
  static const diagram = WorkspacePilotGlyphs.graph;
  static const artifacts = WorkspacePilotGlyphs.package;
  static const shareBundle = WorkspacePilotGlyphs.package;

  /// 文件还在生成。
  static const generating = WorkspacePilotGlyphs.sparkle;

  // ── 图像与视频生成(docs/design/media-generation.md)──────────────
  /// ＋ 面板的「生成」磁贴、设置 › 图像与视频。
  static const generateMedia = WorkspacePilotGlyphs.magicWand;

  /// 模式胶囊、参数弹层:图像 / 视频。
  static const generateImage = WorkspacePilotGlyphs.image;
  static const generateVideo = WorkspacePilotGlyphs.filmStrip;

  /// 查看器:「详情」。
  static const mediaDetails = WorkspacePilotGlyphs.info;

  /// 查看器:变体、编辑、放大。
  static const mediaVary = WorkspacePilotGlyphs.stack;
  static const mediaEdit = WorkspacePilotGlyphs.pencilSimple;
  static const mediaUpscale = WorkspacePilotGlyphs.arrowsInLineVertical;

  /// 权限胶囊:比工作区内修改更宽松。
  static const permissionRisky = WorkspacePilotGlyphs.warning;
  static const web = WorkspacePilotGlyphs.globe;
  static const readText = WorkspacePilotGlyphs.note;

  // ── 功能 ────────────────────────────────────────────────────
  static const terminal = WorkspacePilotGlyphs.terminalWindow;
  static const plugin = WorkspacePilotGlyphs.puzzlePiece;
  static const pluginInventory = WorkspacePilotGlyphs.listBullets;
  static const skill = WorkspacePilotGlyphs.bookOpen;
  static const model = WorkspacePilotGlyphs.cpu;
  static const providers = WorkspacePilotGlyphs.sparkle;

  /// 模型列表里的一个模型。
  static const modelItem = WorkspacePilotGlyphs.cpu;
  static const subagents = WorkspacePilotGlyphs.treeStructure;
  static const workflow = WorkspacePilotGlyphs.flowArrow;
  static const todo = WorkspacePilotGlyphs.listChecks;
  static const goal = WorkspacePilotGlyphs.flag;

  /// 创意工坊: the place itself, and reporting an item there (ui/workshop).
  static const workshop = WorkspacePilotGlyphs.package;
  static const report = WorkspacePilotGlyphs.flag;
  static const plan = WorkspacePilotGlyphs.mapTrifold;
  static const planMode = WorkspacePilotGlyphs.mapTrifold;
  static const jobs = WorkspacePilotGlyphs.clipboardText;
  static const automation = WorkspacePilotGlyphs.alarm;
  static const recurring = WorkspacePilotGlyphs.repeat;
  static const scheduled = WorkspacePilotGlyphs.clock;
  static const time = WorkspacePilotGlyphs.clock;
  static const timeZone = WorkspacePilotGlyphs.globe;
  static const commandTimeout = WorkspacePilotGlyphs.timer;
  static const agentLoop = WorkspacePilotGlyphs.arrowsClockwise;
  static const webSearch = WorkspacePilotGlyphs.globeHemisphereWest;
  static const webApp = WorkspacePilotGlyphs.globe;

  /// 酒馆设置 › 省电渲染.
  static const lowPower = WorkspacePilotGlyphs.batteryPlus;
  static const mention = WorkspacePilotGlyphs.at;
  static const translate = WorkspacePilotGlyphs.translate;
  static const history = WorkspacePilotGlyphs.clockCounterClockwise;
  static const sessionDetails = WorkspacePilotGlyphs.chartLineUp;
  static const trajectory = WorkspacePilotGlyphs.path;
  static const diagnostics = WorkspacePilotGlyphs.stethoscope;
  static const cordis = WorkspacePilotGlyphs.squaresFour;

  /// Bot 发来的可交互面板。
  static const panel = WorkspacePilotGlyphs.squaresFour;
  static const feedback = WorkspacePilotGlyphs.chatCenteredDots;
  static const tool = WorkspacePilotGlyphs.wrench;
  static const tip = WorkspacePilotGlyphs.lightbulb;

  /// 伙伴小屋: she now and then asks you to rest with her (companion_page.dart).
  static const companionInvite = WorkspacePilotGlyphs.chatTeardropText;

  /// 伙伴小屋: her words read aloud (companion_voice.dart). Not the microphone: that is the person's voice.
  static const companionVoice = WorkspacePilotGlyphs.musicNote;

  /// 朗读: a reply read aloud (speech/read_aloud.dart); also the loudspeaker during a call.
  static const readAloud = WorkspacePilotGlyphs.speakerHigh;

  /// 语音通话: start a call with the conversation (speech/call/).
  static const call = WorkspacePilotGlyphs.phone;

  /// 语音通话: hang up.
  static const hangUp = WorkspacePilotGlyphs.phoneDisconnect;

  /// 语音通话: the call's captions in full (as 回放's 全文).
  static const callTranscript = WorkspacePilotGlyphs.article;

  /// 语音通话: the microphone is muted.
  static const micMuted = WorkspacePilotGlyphs.microphoneSlash;

  /// 语音通话: the voice plays at the ear (earpiece), not on the loudspeaker.
  static const earpiece = WorkspacePilotGlyphs.ear;

  /// 「问 AI」: a question about the app for the agent (ui/common/ask_ai.dart).
  static const askAi = WorkspacePilotGlyphs.sparkle;

  /// 「给 dsh-go 点个 star」: the project on GitHub (ui/star/).
  static const starProject = WorkspacePilotGlyphs.star;
  static const important = WorkspacePilotGlyphs.sealWarning;
  static const theme = WorkspacePilotGlyphs.palette;
  static const textSize = WorkspacePilotGlyphs.textAa;
  static const phoneLayout = WorkspacePilotGlyphs.deviceMobile;
  static const account = WorkspacePilotGlyphs.userCircle;
  static const profile = WorkspacePilotGlyphs.user;
  static const avatar = WorkspacePilotGlyphs.userFill;
  static const balance = WorkspacePilotGlyphs.wallet;
  static const shareConfig = WorkspacePilotGlyphs.export;
  static const chart = WorkspacePilotGlyphs.chartBar;

  /// 设置 › 宠物.
  static const pet = WorkspacePilotGlyphs.smiley;

  /// 模式 › 酒馆 (role play).
  static const tavern = WorkspacePilotGlyphs.bookOpen;
  static const lorebook = WorkspacePilotGlyphs.globe;
  static const textSpeed = WorkspacePilotGlyphs.cursorText;
  static const tavernContext = WorkspacePilotGlyphs.clockCounterClockwise;
  static const tavernReplyLength = WorkspacePilotGlyphs.textAlignLeft;
  static const tavernTemperature = WorkspacePilotGlyphs.slidersHorizontal;

  /// The drawer's key to 模式.
  static const modes = WorkspacePilotGlyphs.stack;

  /// 设置 › 隐私与分享.
  static const privacy = WorkspacePilotGlyphs.lockKey;

  // ── 手机操控 ────────────────────────────────────────────────
  static const phoneControl = WorkspacePilotGlyphs.handTap;
  static const readScreen = WorkspacePilotGlyphs.scan;
  static const askFirst = WorkspacePilotGlyphs.handPalm;
  static const askPerTask = WorkspacePilotGlyphs.circleHalf;
  static const noConfirm = WorkspacePilotGlyphs.lightning;
  static const appRules = WorkspacePilotGlyphs.listChecks;
  static const dndMode = WorkspacePilotGlyphs.stack;
  static const keepAlive = WorkspacePilotGlyphs.batteryPlus;
  static const operate = WorkspacePilotGlyphs.handPointing;
  static const alarmClock = WorkspacePilotGlyphs.alarm;
  static const returnToApp = WorkspacePilotGlyphs.arrowBendUpLeft;
  static const backgroundPrompt = WorkspacePilotGlyphs.bell;
  static const overlayOpacity = WorkspacePilotGlyphs.slidersHorizontal;
  static const overlayBall = WorkspacePilotGlyphs.radioButton;
  static const edgeGlow = WorkspacePilotGlyphs.sparkle;

  /// 用系统灵动岛显示: the island at the top of the screen.
  static const systemIsland = WorkspacePilotGlyphs.deviceMobile;

  /// 解除限制, its 「已解除限制」 tag, and its three rules.
  static const unlocks = WorkspacePilotGlyphs.lockSimpleOpen;
  static const unlockSystem = WorkspacePilotGlyphs.gearSix;
  static const unlockSecrets = WorkspacePilotGlyphs.key;
  static const unlockOwnApp = WorkspacePilotGlyphs.browser;

  /// 解除限制's confirmation page: what can go wrong, and the disclaimer.
  static const riskWarning = WorkspacePilotGlyphs.shieldWarning;

  // ── 系统权限(首次启动的「按功能开启」与 设置 › 系统权限)──────
  static const systemAccess = WorkspacePilotGlyphs.shieldCheck;
  static const fileAccess = WorkspacePilotGlyphs.folderUser;
  static const accessibility = WorkspacePilotGlyphs.scan;
  static const overlayPermission = WorkspacePilotGlyphs.stack;
  static const highPower = WorkspacePilotGlyphs.lightning;
  static const autostart = WorkspacePilotGlyphs.power;
  static const backgroundPopUp = WorkspacePilotGlyphs.boxArrowUp;

  // ── DS Bot 与群聊 ───────────────────────────────────────────
  static const bot = WorkspacePilotGlyphs.robot;
  static const groupChat = WorkspacePilotGlyphs.chats;
  static const newGroupChat = WorkspacePilotGlyphs.userPlus;
  static const addMember = WorkspacePilotGlyphs.userPlus;
  static const removeMember = WorkspacePilotGlyphs.userMinus;
  static const makeAdmin = WorkspacePilotGlyphs.crownSimple;
  static const team = WorkspacePilotGlyphs.usersThree;
  static const conversations = WorkspacePilotGlyphs.chats;
  static const chat = WorkspacePilotGlyphs.chatCircle;
  static const announcement = WorkspacePilotGlyphs.megaphone;
  static const nameTag = WorkspacePilotGlyphs.identificationBadge;
  static const botRole = WorkspacePilotGlyphs.briefcase;
  static const color = WorkspacePilotGlyphs.palette;
  static const today = WorkspacePilotGlyphs.calendarDot;
  static const lastWeek = WorkspacePilotGlyphs.calendarDots;
  static const lastMonth = WorkspacePilotGlyphs.calendar;
  static const fullLog = WorkspacePilotGlyphs.receipt;
  static const working = WorkspacePilotGlyphs.hammer;
  static const presetStandard = WorkspacePilotGlyphs.wrench;
  static const presetMinimal = WorkspacePilotGlyphs.square;
  static const presetCordis = WorkspacePilotGlyphs.magicWand;
  static const presetPtc = WorkspacePilotGlyphs.cards;

  // ── 论坛与社区 ──────────────────────────────────────────────
  static const forum = WorkspacePilotGlyphs.chats;
  static const community = WorkspacePilotGlyphs.usersFour;
  static const newTopic = WorkspacePilotGlyphs.chatTeardropText;
  static const moved = WorkspacePilotGlyphs.folderArrowRight;
  static const invite = WorkspacePilotGlyphs.userPlus;
  static const reminder = WorkspacePilotGlyphs.alarm;
  static const reaction = WorkspacePilotGlyphs.smiley;
  static const badgeEarned = WorkspacePilotGlyphs.medal;
  static const poll = WorkspacePilotGlyphs.chartBar;
  static const playVideo = WorkspacePilotGlyphs.playCircle;
  static const mail = WorkspacePilotGlyphs.envelopeSimple;
  static const write = WorkspacePilotGlyphs.notePencil;

  /// 接着写: the reply keeps talking (not an arrow, which reads as send).
  static const continueReply = WorkspacePilotGlyphs.chatCenteredDots;
  static const featured = WorkspacePilotGlyphs.sparkle;
  static const bug = WorkspacePilotGlyphs.bug;
  static const school = WorkspacePilotGlyphs.graduationCap;
  static const travel = WorkspacePilotGlyphs.suitcase;
  static const calendar = WorkspacePilotGlyphs.calendarBlank;

  /// 社区里的外部渠道。
  static const wechat = WorkspacePilotGlyphs.chatCircleFill;
  static const qq = WorkspacePilotGlyphs.usersThreeFill;
  static const telegram = WorkspacePilotGlyphs.paperPlaneRight;
  static const discord = WorkspacePilotGlyphs.headset;
}
