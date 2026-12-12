import AppKit

@MainActor
protocol SearchBarDelegate: AnyObject {
    func searchBar(_ searchBar: SearchBarView, didChangeQuery query: String)
    func searchBarDidRequestNext(_ searchBar: SearchBarView)
    func searchBarDidRequestPrevious(_ searchBar: SearchBarView)
    func searchBarDidClose(_ searchBar: SearchBarView)
}

@MainActor
final class SearchBarView: NSView, NSTextFieldDelegate {
    weak var searchDelegate: SearchBarDelegate?

    private let searchField = NSTextField()
    private let matchCountLabel = NSTextField(labelWithString: "")
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let closeButton = NSButton()

    override init(frame: NSRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    var queryForTesting: String { searchField.stringValue }
    var matchLabelForTesting: String { matchCountLabel.stringValue }

    func setQuery(_ query: String) {
        searchField.stringValue = query
    }

    func focus() {
        window?.makeFirstResponder(searchField)
        searchField.selectText(nil)
    }

    func searchFieldOwnsFocus(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder === searchField { return true }
        if let responderView = responder as? NSView,
           responderView.isDescendant(of: searchField) {
            return true
        }
        if let fieldEditor = responder as? NSTextView {
            return (fieldEditor.delegate as AnyObject?) === searchField
        }
        return false
    }

    func clear() {
        setQuery("")
        updateMatchInfo(total: 0, current: 0)
    }

    func updateMatchInfo(total: Int, current: Int) {
        if total == 0 {
            matchCountLabel.stringValue = searchField.stringValue.isEmpty ? "" : "No matches"
        } else {
            matchCountLabel.stringValue = "\(current) of \(total)"
        }
        previousButton.isEnabled = total > 0
        nextButton.isEnabled = total > 0
    }

    private func setupViews() {
        identifier = NSUserInterfaceItemIdentifier("channel-search-bar")
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Search channel output"
        searchField.font = NSFont.systemFont(ofSize: 13)
        searchField.delegate = self
        searchField.setAccessibilityIdentifier("channel-search-field")
        searchField.setAccessibilityLabel("Search channel output")

        matchCountLabel.translatesAutoresizingMaskIntoConstraints = false
        matchCountLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        matchCountLabel.textColor = .secondaryLabelColor
        matchCountLabel.setAccessibilityIdentifier("channel-search-match-count")
        matchCountLabel.setAccessibilityLabel("Search match count")

        configureButton(previousButton, title: "◀", identifier: "search-previous", label: "Previous match", action: #selector(previousClicked))
        configureButton(nextButton, title: "▶", identifier: "search-next", label: "Next match", action: #selector(nextClicked))
        configureButton(closeButton, title: "×", identifier: "search-close", label: "Close search", action: #selector(closeClicked))

        addSubview(searchField)
        addSubview(matchCountLabel)
        addSubview(previousButton)
        addSubview(nextButton)
        addSubview(closeButton)

        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            searchField.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
            matchCountLabel.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 10),
            matchCountLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            previousButton.leadingAnchor.constraint(equalTo: matchCountLabel.trailingAnchor, constant: 8),
            previousButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            nextButton.leadingAnchor.constraint(equalTo: previousButton.trailingAnchor, constant: 2),
            nextButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.leadingAnchor.constraint(greaterThanOrEqualTo: nextButton.trailingAnchor, constant: 12),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Channel output search")
    }

    private func configureButton(
        _ button: NSButton,
        title: String,
        identifier: String,
        label: String,
        action: Selector
    ) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.title = title
        button.bezelStyle = .recessed
        button.isBordered = false
        button.target = self
        button.action = action
        button.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(label)
        button.toolTip = label
    }

    nonisolated func controlTextDidChange(_ notification: Notification) {
        MainActor.assumeIsolated {
            searchDelegate?.searchBar(self, didChangeQuery: searchField.stringValue)
        }
    }

    nonisolated func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        MainActor.assumeIsolated {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                searchDelegate?.searchBarDidRequestNext(self)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                searchDelegate?.searchBarDidClose(self)
                return true
            }
            return false
        }
    }

    @objc private func previousClicked() {
        searchDelegate?.searchBarDidRequestPrevious(self)
    }

    @objc private func nextClicked() {
        searchDelegate?.searchBarDidRequestNext(self)
    }

    @objc private func closeClicked() {
        searchDelegate?.searchBarDidClose(self)
    }
}
