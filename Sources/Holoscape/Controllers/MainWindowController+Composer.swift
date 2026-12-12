import AppKit

// MARK: - Composer Presentation, Focus & InputBoxViewDelegate

extension MainWindowController {

    func bindAlternateScreenObservation(for channel: ChannelController) {
        guard ptyChannelTypes.contains(channel.channelType),
              let terminalView = channel.contentView as? HoloscapeTerminalView else { return }

        composerStates.updateAlternateScreenActive(terminalView.isAlternateScreenActive, for: channel.channelId)
        terminalView.onAlternateScreenChanged = { [weak self, weak channel] active in
            guard let self, let channel else { return }
            self.composerStates.updateAlternateScreenActive(active, for: channel.channelId)
            guard self.activeChannelId == channel.channelId else { return }
            self.applyComposerPresentation(for: channel)
        }
    }

    func applyComposerPresentation(for channel: ChannelController, focusInput: Bool = true) {
        let supportsRaw = ptyChannelTypes.contains(channel.channelType)
        let inputAvailable = !supportsRaw || channel.state == .active
        let unavailableInputOwnedFocus = !inputAvailable && (
            firstResponderBelongs(to: inputBox)
                || firstResponderBelongs(to: inputRecoveryButton)
                || firstResponderBelongs(to: channel.contentView)
        )
        let mode = supportsRaw ? composerStates.state(for: channel.channelId).effectiveMode : .composer

        composerModeControl.isHidden = false
        composerModeControl.setEnabled(inputAvailable, forSegment: 0)
        composerModeControl.setEnabled(inputAvailable && supportsRaw, forSegment: 1)
        composerModeControl.selectedSegment = inputAvailable && mode == .rawTerminal ? 1 : 0
        composerModeControl.setAccessibilityValue(inputAvailable && mode == .rawTerminal ? "Raw Terminal" : "Composer")
        composerModeControl.toolTip = !inputAvailable
            ? "Input is unavailable until this session is restored"
            : mode == .rawTerminal
            ? "Raw Terminal: keystrokes go directly to the terminal"
            : "Composer: Enter sends · Shift-Enter adds a line"

        inputBox.isEditable = inputAvailable
        inputBox.isSelectable = true
        inputUnavailableView.isHidden = inputAvailable
        if inputAvailable {
            inputUnavailableLabel.stringValue = ""
            inputRecoveryButton.isHidden = true
        } else {
            configureUnavailableInputState(for: channel)
        }

        let isRaw = inputAvailable && supportsRaw && mode == .rawTerminal
        let hideResizeHandle = isIslandsModeActive || isRaw || !inputAvailable
        inputContainer.isHidden = isRaw || !inputAvailable
        inputResizeHandle.isHidden = hideResizeHandle
        inputResizeHandleHeightConstraint?.constant = hideResizeHandle ? 0 : inputResizeHandleHeight
        inputHeightConstraint?.constant = isRaw ? 0 : clampedComposerInputHeight(userInputPanelHeight ?? inputMinHeight)
        if focusInput {
            self.focusInput(for: channel)
        } else {
            repairFocusAfterPresentationChange(
                for: channel,
                inputAvailable: inputAvailable,
                unavailableInputOwnedFocus: unavailableInputOwnedFocus
            )
        }
    }

    private func repairFocusAfterPresentationChange(
        for channel: any ChannelController,
        inputAvailable: Bool,
        unavailableInputOwnedFocus: Bool
    ) {
        if inputAvailable {
            guard unavailableInputFocusChannelID == channel.channelId else { return }
            defer { clearUnavailableInputFocusRedirect() }
            guard window.firstResponder === unavailableInputFocusResponder else { return }
            focusInput(for: channel)
            return
        }

        if unavailableInputOwnedFocus {
            focusInput(for: channel)
        } else {
            clearUnavailableInputFocusRedirect()
        }
    }

    func focusInput(for channel: any ChannelController) {
        let supportsRaw = ptyChannelTypes.contains(channel.channelType)
        let inputAvailable = !supportsRaw || channel.state == .active
        if !inputAvailable {
            let target = !inputRecoveryButton.isHidden && inputRecoveryButton.isEnabled
                ? inputRecoveryButton
                : channel.contentView
            if window.makeFirstResponder(target) {
                unavailableInputFocusChannelID = channel.channelId
                unavailableInputFocusResponder = window.firstResponder
            } else {
                clearUnavailableInputFocusRedirect()
            }
            return
        }
        clearUnavailableInputFocusRedirect()
        if supportsRaw && composerStates.state(for: channel.channelId).effectiveMode == .rawTerminal {
            window.makeFirstResponder(channel.contentView)
        } else {
            window.makeFirstResponder(inputBox)
            resizeInputBox()
        }
    }

    func firstResponderBelongs(to view: NSView) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if responder === view { return true }
        if let responderView = responder as? NSView,
           responderView.isDescendant(of: view) {
            return true
        }
        if let fieldEditor = responder as? NSTextView,
           let delegateView = fieldEditor.delegate as? NSView,
           (delegateView === view || delegateView.isDescendant(of: view)) {
            return true
        }
        return false
    }

    private func clearUnavailableInputFocusRedirect() {
        unavailableInputFocusChannelID = nil
        unavailableInputFocusResponder = nil
    }

    private func configureUnavailableInputState(for channel: any ChannelController) {
        switch channel.state {
        case .connecting:
            inputUnavailableLabel.stringValue = "Session is connecting"
        case .stale, .disconnected:
            inputUnavailableLabel.stringValue = "Session stopped"
        case .active:
            inputUnavailableLabel.stringValue = ""
        }

        if let recoveryAction = channel.recoveryAction {
            inputRecoveryButton.title = recoveryAction.menuTitle
            inputRecoveryButton.toolTip = recoveryAction.operatorGuidance
            inputRecoveryButton.setAccessibilityLabel(recoveryAction.menuTitle)
            inputRecoveryButton.setAccessibilityHelp(recoveryAction.operatorGuidance)
            inputRecoveryButton.isEnabled = channelMutationEnabled
            inputRecoveryButton.isHidden = false
        } else {
            inputRecoveryButton.title = ""
            inputRecoveryButton.toolTip = nil
            inputRecoveryButton.setAccessibilityLabel(nil)
            inputRecoveryButton.setAccessibilityHelp(nil)
            inputRecoveryButton.isHidden = true
        }
    }

    @objc func recoverActiveChannelInput(_ sender: NSButton) {
        guard channelMutationEnabled,
              let id = activeChannelId,
              channelManager.recoverChannel(id: id) != nil,
              let channel = channelManager.channel(for: id) else { return }
        applyComposerPresentation(for: channel)
        refreshAllTabs()
    }

    @objc func composerModeControlChanged(_ control: NSSegmentedControl) {
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id),
              ptyChannelTypes.contains(channel.channelType),
              channel.state == .active else {
            control.selectedSegment = 0
            return
        }
        let mode: ComposerPresentationMode = control.selectedSegment == 1 ? .rawTerminal : .composer
        composerStates.updateDraft(inputBox.string, for: id)
        composerStates.updateManualMode(mode, for: id)
        applyComposerPresentation(for: channel)
    }

    // MARK: - InputBoxViewDelegate

    func inputBoxView(
        _ inputBox: InputBoxView,
        didSubmitText text: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id) else {
            completion(false)
            return
        }
        guard !ptyChannelTypes.contains(channel.channelType) || channel.state == .active else {
            NSSound.beep()
            completion(false)
            return
        }
        let channelName = channel.displayLabel
        channel.submitInput(text) { [weak self, weak channel] succeeded in
            guard let self else {
                completion(false)
                return
            }
            guard succeeded, channel != nil else {
                NSSound.beep()
                completion(false)
                return
            }
            self.historyBuffer.recordCommand(text, channelName: channelName)
            if self.activeChannelId == id {
                self.resizeInputBox()
                self.window.makeFirstResponder(inputBox)
            }
            completion(true)
        }
    }

    func inputBoxView(_ inputBox: InputBoxView, didChangeDraft text: String) {
        guard let id = activeChannelId else { return }
        composerStates.updateDraft(text, for: id)
        resizeInputBox()
    }

    @objc func inputTextDidChange(_ notification: Notification) {
        resizeInputBox()
    }

    func inputResizeHandleView(_ view: InputResizeHandleView, didDragBy deltaY: CGFloat) {
        guard !inputContainer.isHidden else { return }
        let currentHeight = inputHeightConstraint?.constant ?? inputMinHeight
        let nextHeight = clampedComposerInputHeight(currentHeight + deltaY)
        userInputPanelHeight = nextHeight
        inputHeightConstraint?.constant = nextHeight
        rightPaneContentHost.layoutSubtreeIfNeeded()
    }

    private func resizeInputBox() {
        guard !inputContainer.isHidden else { return }
        guard let layoutManager = inputBox.layoutManager,
              let textContainer = inputBox.textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let usedHeight = layoutManager.usedRect(for: textContainer).height
        let padding = inputBox.textContainerInset.height * 2
        inputHeightConstraint?.constant = clampedComposerInputHeight(usedHeight + padding)
    }

    func clampedComposerInputHeight(_ desired: CGFloat) -> CGFloat {
        let maxAllowed = isIslandsModeActive ? maxHeightForActiveComposerIsland() : inputMaxHeight
        let effectiveMin = min(userInputPanelHeight ?? inputMinHeight, maxAllowed)
        return min(max(desired, effectiveMin), maxAllowed)
    }

    private func maxHeightForActiveComposerIsland() -> CGFloat {
        let modeOverhead: CGFloat = 36 // 30pt composerModeControl + 2pt gap + 4pt bottom inset
        if let composerDesc = activeIslandsDescriptor?.composer {
            let pad = composerDesc.padding ?? SkinLayoutInsets(top: 0, right: 0, bottom: 0, left: 0)
            let contentHeight = CGFloat(composerDesc.rect.height) - pad.top - pad.bottom
            return min(inputMaxHeight, max(24, contentHeight - modeOverhead))
        }
        if let screenDesc = activeIslandsDescriptor?.screen {
            let pad = screenDesc.padding ?? SkinLayoutInsets(top: 0, right: 0, bottom: 0, left: 0)
            let contentHeight = CGFloat(screenDesc.rect.height) - pad.top - pad.bottom
            let tabHeight: CGFloat = (activeIslandsDescriptor?.tabs == nil && !sidebarExpanded) ? 32 : 0
            let available = max(inputMinHeight, (contentHeight - tabHeight - modeOverhead) * 0.45)
            return min(inputMaxHeight, available)
        }
        return inputMaxHeight
    }

    func inputBoxViewDidRequestPreviousHistory(_ inputBox: InputBoxView) {
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id),
              let prev = channel.commandHistory.previous() else { return }
        inputBox.setHistoryText(prev)
    }

    func inputBoxViewDidRequestNextHistory(_ inputBox: InputBoxView) {
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id) else { return }
        if let next = channel.commandHistory.next() {
            inputBox.setHistoryText(next)
        } else {
            inputBox.restoreDraftAfterHistory()
        }
    }
}
