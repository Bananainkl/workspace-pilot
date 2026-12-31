import SwiftUI
import UIKit

/// Native UIKit composer input tailored for iPadOS hardware keyboards & CJK IME:
/// - Plain Return (`↵`) always inserts a newline and never prematurely sends.
/// - `⌘ + Return` triggers `onCommandSubmit` (guarded against active IME `markedTextRange`).
/// - `Escape` resigns first responder cleanly when not composing IME text.
/// - Pins `contentOffset = .zero` while `!isScrollEnabled` so pressing Return never scrolls Line 1 out of view.
/// - Deterministically notifies SwiftUI of exact height changes via `measuredHeight` binding.
@MainActor
final class WorkspacePilotComposerUITextView: UITextView {
    var onCommandSubmit: (() -> Void)?
    var onHeightChange: ((CGFloat) -> Void)?

    let placeholderLabel = UILabel()
    private let minComposerHeight: CGFloat = 36
    private let maxComposerHeight: CGFloat = 132
    private var lastReportedHeight: CGFloat = 36
    private var lastMeasuredWidth: CGFloat = 0
    private(set) var currentComposerHeight: CGFloat = 36
    private var placeholderTrailingConstraint: NSLayoutConstraint?

    override var contentOffset: CGPoint {
        get { super.contentOffset }
        set {
            if !isScrollEnabled {
                if super.contentOffset != .zero {
                    super.contentOffset = .zero
                }
            } else {
                super.contentOffset = newValue
            }
        }
    }

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        if !isScrollEnabled {
            super.setContentOffset(.zero, animated: false)
        } else {
            super.setContentOffset(contentOffset, animated: animated)
        }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        backgroundColor = .clear
        font = .systemFont(ofSize: 17)
        textContainerInset = UIEdgeInsets(top: 7, left: 0, bottom: 7, right: 0)
        textContainer.lineFragmentPadding = 0
        isScrollEnabled = false
        alwaysBounceVertical = false
        showsHorizontalScrollIndicator = false
        returnKeyType = .default
        enablesReturnKeyAutomatically = false
        keyboardDismissMode = .interactive
        accessibilityIdentifier = "chat_composer_input"
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)

        placeholderLabel.font = .systemFont(ofSize: 17)
        placeholderLabel.numberOfLines = 1
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)

        let trailing = placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: frameLayoutGuide.trailingAnchor, constant: -2)
        placeholderTrailingConstraint = trailing
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor, constant: textContainerInset.top),
            trailing,
        ])
    }

    func updatePlaceholder(_ value: String, color: UIColor) {
        if placeholderLabel.text != value {
            placeholderLabel.text = value
        }
        placeholderLabel.textColor = color
        refreshPlaceholderVisibility()
    }

    func refreshPlaceholderVisibility() {
        placeholderLabel.isHidden = !text.isEmpty || markedTextRange != nil
    }

    func computedComposerHeight(forWidth width: CGFloat) -> CGFloat {
        let targetWidth = max(120, width)
        let fitting = sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude)).height
        let clamped = min(maxComposerHeight, max(minComposerHeight, ceil(fitting)))
        let shouldScroll = fitting > maxComposerHeight + 1
        if isScrollEnabled != shouldScroll {
            isScrollEnabled = shouldScroll
        }
        if !shouldScroll && super.contentOffset != .zero {
            super.setContentOffset(.zero, animated: false)
        }
        return clamped
    }

    @discardableResult
    func recalculateHeight(forWidth width: CGFloat? = nil, forceNotify: Bool = false) -> CGFloat {
        let candidate = width ?? bounds.width
        let effectiveWidth = candidate > 10 ? candidate : 300
        let height = computedComposerHeight(forWidth: effectiveWidth)
        currentComposerHeight = height
        if forceNotify || abs(height - lastReportedHeight) > 0.5 {
            lastReportedHeight = height
            invalidateIntrinsicContentSize()
            onHeightChange?(height)
        }
        if isScrollEnabled {
            ensureCaretVisible()
        } else if super.contentOffset != .zero {
            super.setContentOffset(.zero, animated: false)
        }
        return height
    }

    func ensureCaretVisible() {
        guard isScrollEnabled, bounds.height > 1 else { return }
        if let endPos = selectedTextRange?.end {
            let caret = caretRect(for: endPos)
            if !caret.isNull && !caret.isInfinite && !caret.isEmpty && caret.origin.y.isFinite && caret.size.height.isFinite {
                let topLimit = contentOffset.y + textContainerInset.top
                let bottomLimit = contentOffset.y + bounds.height - textContainerInset.bottom
                if caret.maxY > bottomLimit {
                    let targetY = max(0, caret.maxY - bounds.height + textContainerInset.bottom + 4)
                    super.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
                    return
                } else if caret.minY < topLimit {
                    let targetY = max(0, caret.minY - textContainerInset.top)
                    super.setContentOffset(CGPoint(x: 0, y: targetY), animated: false)
                    return
                } else {
                    return
                }
            }
        }
        scrollRangeToVisible(selectedRange)
    }

    func commitMarkedTextIfNeeded() -> String {
        if markedTextRange != nil {
            unmarkText()
        }
        return text ?? ""
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: currentComposerHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastMeasuredWidth) > 0.5 {
            lastMeasuredWidth = bounds.width
            recalculateHeight(forWidth: bounds.width)
        } else if isScrollEnabled {
            ensureCaretVisible()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let sendCmd = UIKeyCommand(
            title: "傳送訊息",
            action: #selector(handleCommandReturn),
            input: "\r",
            modifierFlags: .command
        )
        sendCmd.wantsPriorityOverSystemBehavior = true

        let escCmd = UIKeyCommand(
            title: "收起鍵盤",
            action: #selector(handleEscape),
            input: UIKeyCommand.inputEscape,
            modifierFlags: []
        )
        var list = super.keyCommands ?? []
        list.append(sendCmd)
        list.append(escCmd)
        return list
    }

    @objc func handleCommandReturn() {
        guard markedTextRange == nil else { return }
        onCommandSubmit?()
    }

    @objc func handleEscape() {
        guard markedTextRange == nil else { return }
        resignFirstResponder()
    }
}

struct WorkspacePilotComposerTextView: UIViewRepresentable {
    var sessionID: UUID? = nil
    @Binding var text: String
    var placeholder: String
    var palette: WorkspacePilotPalette
    @Binding var isFocused: Bool
    @Binding var measuredHeight: CGFloat
    var onCommandSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WorkspacePilotComposerUITextView {
        let tv = WorkspacePilotComposerUITextView()
        tv.delegate = context.coordinator
        tv.text = text
        tv.textColor = UIColor(palette.primaryText)
        tv.tintColor = UIColor(palette.googleBluePill)
        tv.updatePlaceholder(placeholder, color: UIColor(palette.secondaryText.opacity(0.88)))
        tv.onCommandSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onCommandSubmit()
        }
        tv.onHeightChange = { [weak coordinator = context.coordinator] h in
            guard let coordinator else { return }
            if abs(coordinator.parent.measuredHeight - h) > 0.5 {
                Task { @MainActor in
                    if abs(coordinator.parent.measuredHeight - h) > 0.5 {
                        coordinator.parent.measuredHeight = h
                    }
                }
            }
        }
        let initialHeight = tv.recalculateHeight(forceNotify: true)
        if abs(measuredHeight - initialHeight) > 0.5 {
            Task { @MainActor in
                if abs(measuredHeight - initialHeight) > 0.5 {
                    measuredHeight = initialHeight
                }
            }
        }
        return tv
    }

    func updateUIView(_ uiView: WorkspacePilotComposerUITextView, context: Context) {
        context.coordinator.parent = self
        uiView.onCommandSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onCommandSubmit()
        }
        uiView.onHeightChange = { [weak coordinator = context.coordinator] h in
            guard let coordinator else { return }
            if abs(coordinator.parent.measuredHeight - h) > 0.5 {
                Task { @MainActor in
                    if abs(coordinator.parent.measuredHeight - h) > 0.5 {
                        coordinator.parent.measuredHeight = h
                    }
                }
            }
        }
        uiView.textColor = UIColor(palette.primaryText)
        uiView.tintColor = UIColor(palette.googleBluePill)
        uiView.updatePlaceholder(placeholder, color: UIColor(palette.secondaryText.opacity(0.88)))

        // Reset immediately on session switch (committing any stray IME marked text so pinyin never leaks).
        let sessionChanged = (context.coordinator.lastSessionID != sessionID)
        context.coordinator.lastSessionID = sessionID
        if sessionChanged {
            if uiView.markedTextRange != nil {
                uiView.unmarkText()
            }
            if uiView.text != text {
                uiView.text = text
                uiView.isScrollEnabled = false
                uiView.setContentOffset(.zero, animated: false)
                uiView.refreshPlaceholderVisibility()
                let resetHeight = uiView.recalculateHeight(forceNotify: true)
                if abs(measuredHeight - resetHeight) > 0.5 {
                    Task { @MainActor in
                        measuredHeight = resetHeight
                    }
                }
            }
        } else if text.isEmpty && !uiView.text.isEmpty && (!uiView.isFirstResponder || uiView.markedTextRange == nil) {
            if uiView.markedTextRange != nil {
                uiView.unmarkText()
            }
            uiView.text = ""
            uiView.isScrollEnabled = false
            uiView.setContentOffset(.zero, animated: false)
            uiView.refreshPlaceholderVisibility()
            let resetHeight = uiView.recalculateHeight(forceNotify: true)
            if abs(measuredHeight - resetHeight) > 0.5 {
                Task { @MainActor in
                    measuredHeight = resetHeight
                }
            }
        } else if uiView.markedTextRange == nil && uiView.text != text {
            uiView.text = text
            uiView.refreshPlaceholderVisibility()
            let syncedHeight = uiView.recalculateHeight(forceNotify: true)
            if abs(measuredHeight - syncedHeight) > 0.5 {
                Task { @MainActor in
                    measuredHeight = syncedHeight
                }
            }
        }

        // Only reconcile first responder when mounted in a window.
        guard uiView.window != nil else { return }
        if isFocused && !uiView.isFirstResponder {
            uiView.becomeFirstResponder()
        } else if !isFocused && uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WorkspacePilotComposerUITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        let effectiveWidth = width > 10 ? width : 300
        let height = uiView.computedComposerHeight(forWidth: effectiveWidth)
        return CGSize(width: effectiveWidth, height: height)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: WorkspacePilotComposerTextView
        var lastSessionID: UUID?

        init(parent: WorkspacePilotComposerTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let composer = textView as? WorkspacePilotComposerUITextView else { return }
            composer.refreshPlaceholderVisibility()
            let nextHeight = composer.recalculateHeight()
            if abs(parent.measuredHeight - nextHeight) > 0.5 {
                parent.measuredHeight = nextHeight
            }
            if composer.markedTextRange == nil {
                if parent.text != composer.text {
                    parent.text = composer.text
                }
            } else {
                // During active CJK IME composition, only notify SwiftUI when empty/non-empty toggles
                // so Send button reacts on the first keystroke without re-rendering on every Pinyin letter.
                let wasEmpty = parent.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let nowEmpty = composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if wasEmpty != nowEmpty {
                    parent.text = composer.text
                }
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.text != textView.text {
                parent.text = textView.text
            }
            if parent.isFocused {
                parent.isFocused = false
            }
        }
    }
}
