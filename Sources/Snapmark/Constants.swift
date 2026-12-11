import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// 앱 정보. 이름과 식별자는 이 파일에서만 정의한다.
enum AppInfo {
    static let name = "Snapmark"
    static let displayName = "Snapmark"
    static let bundleIdentifier = "com.zemyblue.snapmark"
    static let blankTitle = "공백"
}

// MARK: - 도구

/// 편집 도구. select 는 열에 없지만 단축키(V)로 쓸 수 있다.
enum ToolKind: Int, CaseIterable {
    case select, arrow, text, rectangle, roundedRectangle, ellipse, line, marker, highlighter, stamp, pixelate, crop

    var label: String {
        switch self {
        case .select: return "선택·이동"
        case .arrow: return "화살표"
        case .text: return "텍스트"
        case .rectangle: return "직사각형"
        case .roundedRectangle: return "둥근 사각형"
        case .ellipse: return "타원"
        case .line: return "선"
        case .marker: return "마커"
        case .highlighter: return "하이라이터"
        case .stamp: return "스탬프"
        case .pixelate: return "모자이크 처리"
        case .crop: return "자르기/크기 조정"
        }
    }

    /// 도구 메뉴의 ⌥⌘ 단축 글자. 없으면 빈 문자열.
    var menuKey: String {
        switch self {
        case .select: return ""
        case .arrow: return "a"
        case .text: return "t"
        case .rectangle: return "r"
        case .roundedRectangle: return "u"
        case .ellipse: return "o"
        case .line: return "l"
        case .marker: return "m"
        case .highlighter: return "i"
        case .stamp: return "x"
        case .pixelate: return "p"
        case .crop: return "k"
        }
    }

    /// 편집 중이 아닐 때 한 글자로 도구를 고르는 키 위치(한글 입력 상태에서도 같다).
    var keyCode: Int {
        switch self {
        case .select: return kVK_ANSI_V
        case .arrow: return kVK_ANSI_A
        case .text: return kVK_ANSI_T
        case .rectangle: return kVK_ANSI_R
        case .roundedRectangle: return kVK_ANSI_U
        case .ellipse: return kVK_ANSI_O
        case .line: return kVK_ANSI_L
        case .marker: return kVK_ANSI_M
        case .highlighter: return kVK_ANSI_H
        case .stamp: return kVK_ANSI_S
        case .pixelate: return kVK_ANSI_P
        case .crop: return kVK_ANSI_C
        }
    }

    static func forKeyCode(_ code: Int) -> ToolKind? { allCases.first { $0.keyCode == code } }

    /// 색을 쓰는 도구인가. 아니면 색 버튼이 흐려진다.
    var usesColor: Bool {
        switch self {
        case .stamp, .pixelate, .crop: return false
        default: return true
        }
    }

    /// 굵기(글자 크기)를 쓰는 도구인가.
    var usesSize: Bool { usesColor }

    /// 이 도구가 속한 열 버튼.
    var group: ToolGroup {
        switch self {
        case .select, .arrow: return .arrow
        case .text: return .text
        case .rectangle, .roundedRectangle, .ellipse, .line: return .shape
        case .marker, .highlighter: return .pen
        case .stamp: return .stamp
        case .pixelate: return .pixelate
        case .crop: return .crop
        }
    }
}

/// 왼쪽 도구 열의 도구 버튼(묶음 포함). Skitch 순서: 화살표, 글자, 도형, 펜, 스탬프, 모자이크, 자르기.
enum ToolGroup: Int, CaseIterable {
    case arrow, text, shape, pen, stamp, pixelate, crop

    var help: String {
        switch self {
        case .arrow: return AXHelp.arrow
        case .text: return AXHelp.text
        case .shape: return AXHelp.shape
        case .pen: return AXHelp.pen
        case .stamp: return AXHelp.stamp
        case .pixelate: return AXHelp.pixelate
        case .crop: return AXHelp.crop
        }
    }

    /// 묶음 도구의 하위 항목. 없으면 빈 배열.
    var subItems: [SubItem] {
        switch self {
        case .shape: return [.tool(.rectangle), .tool(.roundedRectangle), .tool(.ellipse), .tool(.line)]
        case .pen: return [.tool(.marker), .tool(.highlighter)]
        case .stamp: return StampKind.allCases.map { .stamp($0) }
        case .arrow, .text, .pixelate, .crop: return []
        }
    }

    var isGrouped: Bool { !subItems.isEmpty }

    /// 처음 고른 상태의 도구.
    var defaultTool: ToolKind {
        switch self {
        case .arrow: return .arrow
        case .text: return .text
        case .shape: return .rectangle
        case .pen: return .marker
        case .stamp: return .stamp
        case .pixelate: return .pixelate
        case .crop: return .crop
        }
    }

    /// 어두운 선택 배경을 쓰는 도구(Skitch: 자르기·모자이크).
    var darkSelection: Bool { self == .crop || self == .pixelate }

    /// 도구 열에서의 줄 번호(0부터, 40pt 간격).
    var row: Int { rawValue }
}

/// 하위 열 항목.
enum SubItem: Equatable {
    case tool(ToolKind)
    case stamp(StampKind)

    var help: String {
        switch self {
        case let .tool(t): return t.label
        case let .stamp(k): return k.label
        }
    }
}

/// 하위 열 종류.
enum SubColumnKind: Equatable {
    case group(ToolGroup)
    case color
    case size

    /// 부모 버튼의 줄 번호(색·굵기는 구분선 아래 자리).
    var parentRow: Int {
        switch self {
        case let .group(g): return g.row
        case .color: return ColumnLayout.colorRowEquivalent
        case .size: return ColumnLayout.colorRowEquivalent + 1
        }
    }

    var itemCount: Int {
        switch self {
        case let .group(g): return g.subItems.count
        case .color: return Palette.colors.count + 1
        case .size: return Palette.strokeWidths.count
        }
    }

    /// 첫 항목의 줄 번호. 압정(0번 줄) 다음 칸부터, 부모 줄에 맞추되 아래 끝(6번 줄)을 넘지 않게 올린다.
    /// Skitch: 도형 2, 펜 3, 스탬프 2, 굵기 2, 색 1.
    var firstRow: Int { max(1, min(parentRow, ColumnLayout.lastSubRow - itemCount + 1)) }
}

// MARK: - 스탬프

/// 스탬프 종류. Skitch 하위 열 순서. 그림은 코드로 그린다.
enum StampKind: Int, CaseIterable {
    case rejected, attention, question, approved, perfect

    var label: String {
        switch self {
        case .rejected: return "거부됨"
        case .attention: return "주의"
        case .question: return "질문"
        case .approved: return "승인됨"
        case .perfect: return "완벽함"
        }
    }

    var glyph: String {
        switch self {
        case .rejected: return "✕"
        case .attention: return "!"
        case .question: return "?"
        case .approved: return "✓"
        case .perfect: return "♥"
        }
    }

    var color: NSColor {
        switch self {
        case .rejected: return NSColor(srgbRed: 0.90, green: 0.11, blue: 0.13, alpha: 1)
        case .attention: return NSColor(srgbRed: 0.98, green: 0.55, blue: 0.07, alpha: 1)
        case .question: return NSColor(srgbRed: 0.25, green: 0.56, blue: 0.86, alpha: 1)
        case .approved: return NSColor(srgbRed: 0.13, green: 0.70, blue: 0.20, alpha: 1)
        case .perfect: return NSColor(srgbRed: 0.93, green: 0.16, blue: 0.45, alpha: 1)
        }
    }

    static let defaultKind: StampKind = .question
}

// MARK: - 접근성 도움말 (Snapmark 고유 문구)

enum AXHelp {
    static let arrow = "화살표 그리기"
    static let text = "글자 넣기"
    static let shape = "사각형·원 같은 도형 그리기"
    static let pen = "펜으로 자유롭게 그리기"
    static let stamp = "스탬프 찍기"
    static let crop = "잘라내거나 크기 바꾸기"
    static let pixelate = "모자이크 처리"
    static let color = "선 색"
    static let size = "선 굵기"
    static let pin = "하위 도구를 계속 펼쳐 두기"
    static let expand = "누르면 이쪽으로 캔버스가 넓어집니다"
    static let save = "저장…"
    static let capture = "화면 캡처"
    static let captureMenu = "찍는 방식 고르기"
    static let share = "보내기"
    static let trash = "지우기"
    static let dragOut = "끌어다 다른 앱이나 Finder 에 떨어뜨리면 이미지가 옮겨집니다"
    static let cropMode = "잘라내기"
    static let resizeMode = "크기 바꾸기"
    static let cropToggle = "잘라내기·크기 바꾸기 전환"
    static let cropWidth = "가로"
    static let cropHeight = "세로"
    static let cancel = "취소"
    static let apply = "적용"
}

// MARK: - 화면 치수 (Skitch 2.9 접근성 좌표에서 잰 값)

enum WindowLayout {
    static let defaultSize = NSSize(width: 1292, height: 774)
    /// 도구 7개·색·굵기가 잘리지 않는 높이(도구 묶음 388pt + 위아래 막대).
    static let minSize = NSSize(width: 640, height: 500)
    static let titlebarHeight: CGFloat = 28
    /// 캔버스 오른쪽 끝의 1pt 틈(Skitch 스크롤 영역 1234 = 1292 - 57 - 1).
    static let canvasRightInset: CGFloat = 1
    static let topBarHeight: CGFloat = 42
    static let bottomBarHeight: CGFloat = 32
    /// 창 위쪽에서 캔버스 시작까지.
    static var topChrome: CGFloat { titlebarHeight + topBarHeight }
}

enum TopBarLayout {
    static let saveX: CGFloat = 2
    static let captureButton = NSSize(width: 85, height: 23)
    static let captureButtonY: CGFloat = 6
    static let captureArrow = NSSize(width: 28, height: 28)
    static let captureArrowY: CGFloat = 4
    static let iconButtonWidth: CGFloat = 24
    static let separatorWidth: CGFloat = 2
    static let rightInset: CGFloat = 2
}

enum ColumnLayout {
    static let width: CGFloat = 57
    static let buttonSize: CGFloat = 42
    static let pitch: CGFloat = 40
    static let buttonX: CGFloat = 6
    /// 하위 열은 도구 열 오른쪽 60pt 에 있다가 57pt 밀려 들어온다.
    static let subColumnX: CGFloat = 66
    static let slideDistance: CGFloat = 57
    static let slideDuration: TimeInterval = 0.15
    static let separatorHeight: CGFloat = 28
    static let separatorLineWidth: CGFloat = 40
    static let separatorLineThickness: CGFloat = 2
    /// 구분선 위쪽에서 색 버튼까지.
    static let colorOffsetFromSeparator: CGFloat = 26
    static let toolRows = ToolGroup.allCases.count
    /// 도구 7개 + 구분선 + 색·굵기 전체 높이(388).
    static var stackHeight: CGFloat {
        CGFloat(toolRows) * pitch + colorOffsetFromSeparator + pitch + buttonSize
    }
    static var separatorY: CGFloat { CGFloat(toolRows) * pitch }
    static var colorY: CGFloat { separatorY + colorOffsetFromSeparator }
    static var sizeY: CGFloat { colorY + pitch }
    /// 색 버튼이 40pt 줄로 치면 몇 번째 줄 근처인지(하위 열 배치용).
    static let colorRowEquivalent = 7
    /// 하위 항목이 내려갈 수 있는 마지막 줄(0부터, Skitch: 6).
    static let lastSubRow = 6
    static let cornerRadius: CGFloat = 6
    /// 창이 낮아도 도구 묶음 맨 위가 도구 열 위로 넘어가 잘리지 않게 두는 여백.
    static let minTopMargin: CGFloat = 4
    static let triangleSize: CGFloat = 5
    static let dimmedAlpha: CGFloat = 0.45
}

enum BottomBarLayout {
    static let zoomX: CGFloat = 7
    static let controlY: CGFloat = 4
    static let controlHeight: CGFloat = 24
    static let nameX: CGFloat = 63
    static let sizeRightInset: CGFloat = 12
    static let dragTabSize = NSSize(width: 158, height: 44)
    /// 탭 윗변이 막대 윗변보다 아래로 내려온 거리.
    static let dragTabTopInset: CGFloat = 1
}

/// 글 상자(Skitch 를 켜서 잰 값, 포인트).
enum TextBoxLayout {
    static let barWidth: CGFloat = 2
    static let handleRadius: CGFloat = 7
    static let handleLineWidth: CGFloat = 1.5
    static let cornerDotRadius: CGFloat = 6
    static let selectionLineWidth: CGFloat = 2
    static let selectionPad: CGFloat = 3
    /// 손잡이를 잡는 거리.
    static let handleHit: CGFloat = 10
    /// 입력 칸 안쪽 글 시작 여백(칸 테두리 2 + 줄 여백 2).
    static let fieldInset: CGFloat = 4
    /// 글에 맞춘 폭일 때 커서 자리.
    static let caretRoom: CGFloat = 4
    static let fieldExtraHeight: CGFloat = 2
    /// 줄바꿈 폭의 최소값(글자 크기 배수).
    static let minWrapEms: CGFloat = 1
    /// 모서리 점으로 바꿀 수 있는 글자 크기 범위(포인트).
    static let minFontSize: CGFloat = 6
    static let maxFontSize: CGFloat = 300
}

/// 고른 주석 손잡이(포인트).
enum EditHandleLayout {
    /// 손잡이 점 반지름(Skitch 지름 12pt).
    static let radius: CGFloat = 6
    /// 모양을 따라 겹쳐 그리는 파란 선 굵기(Skitch 화살표 외곽 약 2.2pt).
    static let lineWidth: CGFloat = 2.25
    /// 스탬프 둘레 원 굵기.
    static let ringLineWidth: CGFloat = 1.5
    /// 손잡이 점 바깥 흰 테두리.
    static let ringWidth: CGFloat = 2
    static let hit: CGFloat = 10
}

enum CanvasLayout {
    /// 창에 맞출 때 이미지 둘레 여백.
    static let fitMargin: CGFloat = 40
    static let expandButtonGap: CGFloat = 10
    static let expandButtonLong: CGFloat = 32
    static let expandButtonShort: CGFloat = 20
    /// 확장 버튼 한 번에 늘리는 크기(포인트).
    static let expandStep: CGFloat = 40
    /// 확장 버튼이 나타나는 거리(가장자리에서).
    static let expandHoverDistance: CGFloat = 60
    /// 자르기 모드에서 창에 맞출 때 여백(Skitch 1333×803 → 67%).
    static let cropFitMargin: CGFloat = 67
    /// 자르기 손잡이: 모서리 정사각형, 변 가운데 막대, 잡는 거리.
    static let cropCornerHandle: CGFloat = 8
    static let cropEdgeHandle = CGSize(width: 14, height: 4)
    static let cropHandleHit: CGFloat = 10
    /// 이보다 작게 끌면 새 영역으로 치지 않는다(포인트).
    static let cropMinDrag: CGFloat = 4
}

/// 자르기/크기 조정 모드.
enum CropMode: Int {
    case crop, resize
}

/// 자르기 모드에서 캔버스 위에 뜨는 띠(Skitch 접근성 좌표에서 잰 값, 띠 왼쪽 위 기준).
enum CropStripLayout {
    static let height: CGFloat = 54
    static let iconSize: CGFloat = 34
    static let cropIconCenterX: CGFloat = 30
    static let toggleCenterX: CGFloat = 65
    static let resizeIconCenterX: CGFloat = 109
    static let toggleSize = CGSize(width: 30, height: 16)
    static let fieldSize = CGSize(width: 66, height: 18)
    static let fieldY: CGFloat = 18
    /// 너비 칸 오른쪽 끝에서 높이 칸 왼쪽 끝까지("x" 자리).
    static let fieldGap: CGFloat = 30
    static let buttonSize = CGSize(width: 85, height: 34)
    static let buttonY: CGFloat = 10
    static let buttonGap: CGFloat = 4
    static let rightInset: CGFloat = 19
    /// 크기 조정에서 허용하는 최대 배율.
    static let maxResizeScale: CGFloat = 4
}

/// 영역 캡처 화면(08-area-capture-overlay.png 를 화면 포인트로 잰 값).
enum CaptureOverlayLayout {
    static let dimAlpha: CGFloat = 0.45
    static let handleDiameter: CGFloat = 14
    static let handleHit: CGFloat = 12
    static let minSelection: CGFloat = 3
    static let panelSize = CGSize(width: 233, height: 176)
    /// 패널 오른쪽 아래 모서리가 선택 영역 오른쪽 아래 모서리에서 벗어난 거리.
    static let panelOffsetFromCorner = CGSize(width: 45, height: 27)
    static let panelCornerRadius: CGFloat = 8
    static let screenMargin: CGFloat = 8
    static let fieldSize = CGSize(width: 65, height: 24)
    static let labelRight: CGFloat = 66
    static let fieldX: CGFloat = 76
    static let stepperX: CGFloat = 150
    static let linkX: CGFloat = 186
    static let widthRowCenterY: CGFloat = 43
    static let heightRowCenterY: CGFloat = 84
    static let checkboxY: CGFloat = 104
    static let buttonRowCenterY: CGFloat = 150
    static let cancelButton = CGRect(x: 12, y: 0, width: 60, height: 28)
    static let timerButton = CGRect(x: 84, y: 0, width: 30, height: 28)
    static let fullScreenButton = CGRect(x: 118, y: 0, width: 30, height: 28)
    static let captureButton = CGRect(x: 152, y: 0, width: 69, height: 28)
    /// 오버레이를 내린 뒤 찍기까지 기다리는 시간.
    static let grabDelay: TimeInterval = 0.2
    static let countdownSize: CGFloat = 220
    static let countdownFontSize: CGFloat = 150
}

/// 영역 캡처 패널 글.
enum CaptureOverlayText {
    static let width = "너비"
    static let height = "높이"
    static let showOptions = "고급 옵션 표시"
    static let cancel = "취소"
    static let timed = "시간 예약"
    static let fullScreen = "전체 화면"
    static let capture = "캡처"
    static let aspectLock = "비율 고정"
}

/// 화면 색.
enum Theme {
    static let topBar = NSColor(srgbRed: 0.188, green: 0.188, blue: 0.188, alpha: 1)
    static let column = NSColor(srgbRed: 0.137, green: 0.137, blue: 0.137, alpha: 1)
    static let columnLine = NSColor(srgbRed: 0.27, green: 0.27, blue: 0.27, alpha: 1)
    static let canvas = NSColor(srgbRed: 0.122, green: 0.122, blue: 0.122, alpha: 1)
    static let bottomBar = NSColor(srgbRed: 0.17, green: 0.17, blue: 0.17, alpha: 1)
    static let bottomBarLine = NSColor(srgbRed: 0.10, green: 0.10, blue: 0.10, alpha: 1)
    static let selectedButton = NSColor(white: 0.42, alpha: 1)
    static let selectedCropButton = NSColor(white: 0.06, alpha: 1)
    static let icon = NSColor(white: 0.54, alpha: 1)
    static let iconSelected = NSColor.white
    static let barText = NSColor(white: 0.40, alpha: 1)
    static let barTextBright = NSColor(white: 0.85, alpha: 1)
    static let captureButtonTop = NSColor(white: 0.84, alpha: 1)
    static let captureButtonBottom = NSColor(white: 0.70, alpha: 1)
    static let captureButtonText = NSColor(white: 0.45, alpha: 1)
    static let popover = NSColor(white: 0.40, alpha: 1)
    static let cropStripIcon = NSColor(white: 0.36, alpha: 1)
    static let cropStripIconActive = NSColor(white: 0.46, alpha: 1)
    static let cropFieldBorder = NSColor(white: 0.92, alpha: 1)
    static let cropFieldText = NSColor.white
    static let cropButtonTop = NSColor(white: 0.40, alpha: 1)
    static let cropButtonBottom = NSColor(white: 0.33, alpha: 1)
    static let cropButtonBorder = NSColor(white: 0.20, alpha: 1)
    static let cropButtonText = NSColor(white: 0.90, alpha: 1)
    static let cropDim = NSColor.black.withAlphaComponent(0.55)
    static let captureHandleFill = NSColor(srgbRed: 0.22, green: 0.52, blue: 0.90, alpha: 0.80)
    static let captureHandleRing = NSColor.white.withAlphaComponent(0.55)
    static let capturePanel = NSColor(white: 0.13, alpha: 0.94)
    static let crosshair = NSColor.white.withAlphaComponent(0.85)
    static let countdownBackground = NSColor.black.withAlphaComponent(0.6)
    /// 글 상자: 편집 중 양 끝 막대·손잡이 테두리(Skitch #60B7E1).
    static let textBoxBar = NSColor(srgbRed: 0.376, green: 0.718, blue: 0.882, alpha: 1)
    /// 고른 글을 두르는 파란 선(Skitch 비교 그림에서 막대와 같은 파랑으로 보임. #92CCE5 는 가장자리 번짐).
    static let textBoxSelection = NSColor(srgbRed: 0.376, green: 0.718, blue: 0.882, alpha: 1)
    static let textBoxHandleFill = NSColor.white
    /// 고른 주석 손잡이 점(Skitch #60B7E1, 바깥에 흰 테두리 2pt).
    static let editHandleFill = NSColor(srgbRed: 0.376, green: 0.718, blue: 0.882, alpha: 1)
    /// 고른 주석 모양을 따라 겹쳐 그리는 선(Skitch #7DC3E3).
    static let editHandleLine = NSColor(srgbRed: 0.490, green: 0.765, blue: 0.890, alpha: 1)
    /// 편집 중 글 상자 바탕: 흰색 약 63% (Skitch 에서 빨간 바탕 243,88,46 이 250,193,181 로 보임).
    /// 흰 이미지 위에서는 보이지 않고 어두운 이미지 위에서 밝은 회색.
    static let textBoxFill = NSColor.white.withAlphaComponent(0.63)
}

// MARK: - 확대

enum ZoomLevel: Int, CaseIterable {
    case p25, p50, p100, p200, p400

    var scale: CGFloat {
        switch self {
        case .p25: return 0.25
        case .p50: return 0.5
        case .p100: return 1
        case .p200: return 2
        case .p400: return 4
        }
    }

    var label: String { "\(Int(scale * 100))%" }

    /// 보기 메뉴 단축키(100% 만 ⌘1).
    var menuKey: String { self == .p100 ? "1" : "" }

    static let fitLabel = "창에 맞춤"
    static let fitMenuKey = "0"
    static let minScale: CGFloat = 0.1
    static let maxScale: CGFloat = 4
    /// 창에 맞출 때 이 배율보다 키우지 않는다.
    static let maxFitScale: CGFloat = 1
    static let stepFactor: CGFloat = 1.25
}

// MARK: - 내보내기

enum ExportFormat: Int, CaseIterable {
    case png, jpeg, heic, tiff, pdf

    var label: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .pdf: return "PDF"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        case .pdf: return "pdf"
        }
    }

    var contentType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        case .pdf: return .pdf
        }
    }

    /// 끌어내기 탭 아이콘의 글자 색.
    var badgeColor: NSColor {
        switch self {
        case .png: return NSColor(srgbRed: 0.91, green: 0.20, blue: 0.36, alpha: 1)
        case .jpeg: return NSColor(srgbRed: 0.20, green: 0.55, blue: 0.90, alpha: 1)
        case .heic: return NSColor(srgbRed: 0.55, green: 0.35, blue: 0.85, alpha: 1)
        case .tiff: return NSColor(srgbRed: 0.20, green: 0.65, blue: 0.40, alpha: 1)
        case .pdf: return NSColor(srgbRed: 0.85, green: 0.15, blue: 0.15, alpha: 1)
        }
    }

    static var saved: ExportFormat {
        get { ExportFormat(rawValue: UserDefaults.standard.integer(forKey: DefaultsKey.lastExportFormat.rawValue)) ?? .png }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.lastExportFormat.rawValue) }
    }
}

// MARK: - 캡처

/// 전역 단축키로 부르는 캡처. 시스템 단축키(⌘⇧3/4/5)와 겹치지 않게 ⌃⇧ 조합을 쓴다.
enum CaptureMode: Int, CaseIterable {
    case area, fullScreen, timedFullScreen

    static var timerSeconds: Int {
        let v = UserDefaults.standard.integer(forKey: DefaultsKey.captureDelay.rawValue)
        return DefaultsKey.captureDelayRange.contains(v) ? v : DefaultsKey.defaultCaptureDelay
    }

    var label: String {
        switch self {
        case .area: return "영역·창 캡처"
        case .fullScreen: return "전체 화면 캡처"
        case .timedFullScreen: return "\(CaptureMode.timerSeconds)초 후 전체 화면 캡처"
        }
    }

    var hotKeyCode: UInt32 {
        switch self {
        case .area: return UInt32(kVK_ANSI_5)
        case .fullScreen: return UInt32(kVK_ANSI_6)
        case .timedFullScreen: return UInt32(kVK_ANSI_7)
        }
    }

    static let hotKeyModifiers = UInt32(controlKey | shiftKey)

    var menuKeyEquivalent: String {
        switch self {
        case .area: return "5"
        case .fullScreen: return "6"
        case .timedFullScreen: return "7"
        }
    }

    static let menuModifiers: NSEvent.ModifierFlags = [.control, .shift]

    /// screencapture 인자. -x: 소리 끔, -i: 대화형, -m: 주 모니터.
    var screencaptureArguments: [String] {
        switch self {
        case .area: return ["-i", "-x"]
        case .fullScreen: return ["-x", "-m"]
        case .timedFullScreen: return ["-x", "-m", "-T", String(CaptureMode.timerSeconds)]
        }
    }
}

/// 앱 안 "캡처" 메뉴 항목(Skitch 단축키 조합).
enum CaptureCommand: Int, CaseIterable {
    case crosshair, previousArea, timedCrosshair, fullScreen, window

    var label: String {
        switch self {
        case .crosshair: return "십자 기호 스냅샷"
        case .previousArea: return "이전 스냅샷 영역"
        case .timedCrosshair: return "시간 예약된 십자 기호 스냅샷"
        case .fullScreen: return "전체 화면 스냅샷"
        case .window: return "창 스냅샷…"
        }
    }

    var keyEquivalent: String {
        switch self {
        case .crosshair, .previousArea, .timedCrosshair: return "5"
        case .fullScreen: return "6"
        case .window: return "w"
        }
    }

    /// 메뉴는 ⇧+숫자 조합을 글자로 맞추지 못하므로 키 위치로도 맞춘다.
    var keyCode: Int {
        switch self {
        case .crosshair, .previousArea, .timedCrosshair: return kVK_ANSI_5
        case .fullScreen: return kVK_ANSI_6
        case .window: return kVK_ANSI_W
        }
    }

    static func matching(keyCode: Int, flags: NSEvent.ModifierFlags) -> CaptureCommand? {
        let f = flags.intersection([.command, .shift, .option, .control])
        return allCases.first { $0.keyCode == keyCode && $0.modifiers == f }
    }

    var modifiers: NSEvent.ModifierFlags {
        switch self {
        case .crosshair, .fullScreen, .window: return [.command, .shift]
        case .previousArea: return [.command, .shift, .option]
        case .timedCrosshair: return [.command, .shift, .control]
        }
    }
}

/// 위 막대 "▾" 말풍선 항목.
enum CapturePopoverItem: Int, CaseIterable {
    case fullScreen, area, timed, open, blank

    var label: String {
        switch self {
        case .fullScreen: return "전체 화면"
        case .area: return "화면 캡처…"
        case .timed: return "화면 캡처 시간 예약"
        case .open: return "이미지 또는 PDF 열기…"
        case .blank: return AppInfo.blankTitle
        }
    }
}

// MARK: - 설정

/// UserDefaults 키. 모든 키는 여기서만 정의한다.
enum DefaultsKey: String, CaseIterable {
    case lastExportFormat
    case arrowAtShapeStart
    case typeToCreateText
    case autoExpandCanvas
    case showCaptureOptions
    case captureDelay
    case pdfScaleMode
    case lastCaptureRect
    case autoCheckUpdates
    case lastUpdateCheck
    case skippedUpdateVersion

    static let defaultCaptureDelay = 5
    static let captureDelayRange = 1...15

    /// 처음 실행할 때의 기본값.
    static var registrationDefaults: [String: Any] {
        [
            DefaultsKey.arrowAtShapeStart.rawValue: false,
            DefaultsKey.typeToCreateText.rawValue: true,
            DefaultsKey.autoExpandCanvas.rawValue: true,
            DefaultsKey.showCaptureOptions.rawValue: true,
            DefaultsKey.captureDelay.rawValue: defaultCaptureDelay,
            DefaultsKey.pdfScaleMode.rawValue: PDFScaleMode.printSize.rawValue,
            DefaultsKey.autoCheckUpdates.rawValue: true,
        ]
    }

    var bool: Bool { UserDefaults.standard.bool(forKey: rawValue) }
}

enum PDFScaleMode: Int, CaseIterable {
    case pointPerPixel, printSize

    var label: String {
        switch self {
        case .pointPerPixel: return "1 포인트는 1 스크린 픽셀과 동일"
        case .printSize: return "스크린에서의 크기가 인쇄물의 크기와 동일"
        }
    }
}

// MARK: - 색과 굵기

/// 색과 굵기 선택지. 한 곳에서만 정의한다.
enum Palette {
    static let colors: [NSColor] = [
        NSColor(srgbRed: 0.93, green: 0.23, blue: 0.14, alpha: 1), // 빨강
        NSColor(srgbRed: 0.95, green: 0.58, blue: 0.24, alpha: 1), // 주황
        NSColor(srgbRed: 1.00, green: 0.93, blue: 0.29, alpha: 1), // 노랑
        NSColor(srgbRed: 0.36, green: 0.83, blue: 0.29, alpha: 1), // 초록
        NSColor(srgbRed: 0.25, green: 0.55, blue: 0.96, alpha: 1), // 파랑
        NSColor(srgbRed: 0.91, green: 0.25, blue: 0.42, alpha: 1), // 분홍
        NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1), // 흰색
        NSColor(srgbRed: 0.00, green: 0.00, blue: 0.00, alpha: 1), // 검정
    ]
    static let colorNames = ["빨강", "주황", "노랑", "초록", "파랑", "분홍", "흰색", "검정"]
    static let customColorName = "사용자 색"
    static let defaultColorIndex = 0

    /// 굵기 단계(포인트). 실제 픽셀 굵기는 이미지 배율을 곱한다.
    /// Skitch "보통" 선·도형 굵기 3pt 를 잼. 나머지 단계는 글자 크기에서 잰 비율(두 단계마다 2배)로 채움(SPEC §1-4).
    static let strokeWidths: [CGFloat] = [1.5, 2.1, 3, 4.2, 6]
    /// 같은 단계의 글자 크기(포인트). Skitch 가장 작게·보통·가장 크게 글자 높이 10·20.5·40pt 를 잼(작게·크게는 비율로 채움).
    static let fontSizes: [CGFloat] = [14, 20, 28, 40, 56]
    static let defaultSizeIndex = 2
    static let sizeLabels = ["가장 작게", "작게", "보통", "크게", "가장 크게"]

    /// 스탬프 반지름(포인트).
    static let stampRadius: CGFloat = 30
}
