import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ContextUI
import UndoUI
import TelegramUniversalVideoContent

/// The Clips tab's glyph: a video card with a play triangle cut out of it and the next clip as a narrow strip on its
/// left, in the family of the News tab's glyph (a sheet with a strip on its left).
private func clipsTabIcon() -> UIImage? {
    return generateImage(CGSize(width: 30.0, height: 30.0), rotatedContext: { size, context in
        context.clear(CGRect(origin: CGPoint(), size: size))
        context.setFillColor(UIColor.black.cgColor)
        let card = UIBezierPath(roundedRect: CGRect(x: 9.0, y: 3.5, width: 18.0, height: 24.0), cornerRadius: 5.5)
        let play = UIBezierPath()
        play.move(to: CGPoint(x: 15.8, y: 12.1))
        play.addLine(to: CGPoint(x: 15.8, y: 18.9))
        play.addQuadCurve(to: CGPoint(x: 16.9, y: 19.6), controlPoint: CGPoint(x: 15.8, y: 20.2))
        play.addLine(to: CGPoint(x: 22.0, y: 16.4))
        play.addQuadCurve(to: CGPoint(x: 22.0, y: 14.6), controlPoint: CGPoint(x: 23.1, y: 15.5))
        play.addLine(to: CGPoint(x: 16.9, y: 11.4))
        play.addQuadCurve(to: CGPoint(x: 15.8, y: 12.1), controlPoint: CGPoint(x: 15.8, y: 10.8))
        play.close()
        card.append(play)
        card.usesEvenOddFillRule = true
        context.addPath(card.cgPath)
        context.fillPath(using: .evenOdd)
        context.addPath(UIBezierPath(roundedRect: CGRect(x: 2.5, y: 8.0, width: 4.0, height: 15.0), cornerRadius: 2.0).cgPath)
        context.fillPath()
    })?.withRenderingMode(.alwaysTemplate)
}

private final class ClipsContextReferenceContentSource: ContextReferenceContentSource {
    private let sourceView: UIView

    init(sourceView: UIView) {
        self.sourceView = sourceView
    }

    func transitionInfo() -> ContextControllerReferenceViewInfo? {
        return ContextControllerReferenceViewInfo(referenceView: self.sourceView, contentAreaInScreenSpace: mainWindowScreenBounds)
    }
}

/// Clips: short videos from channels in a tab of their own, before Chats (where Telegram puts its own News tab).
/// Swipe up for the next clip; like, comments, share and "⋯" on the right; the channel and Join at the bottom.
/// "⋯" → Watch in Chats hands the playing clip to Telegram's own floating video window and goes to Chats: the clip
/// plays on over the chats and inside a chat, and the window's expand button brings it back here.
public final class ClipsScreen: ViewController {
    private let context: AccountContext
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?
    private var linkDisposable: Disposable?
    private weak var overlayNode: OverlayUniversalVideoNode?

    private var clipsNode: ClipsScreenNode {
        return self.displayNode as! ClipsScreenNode
    }

    public init(context: AccountContext) {
        self.context = context
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }

        super.init(navigationBarPresentationData: nil)

        // the clips are dark whatever the theme: white status bar
        self.statusBar.statusBarStyle = .White
        self.title = "Clips"
        self.tabBarItem.title = "Clips"
        let icon = clipsTabIcon()
        self.tabBarItem.image = icon
        self.tabBarItem.selectedImage = icon

        self.presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] presentationData in
            guard let self else {
                return
            }
            self.presentationData = presentationData
            if self.isNodeLoaded {
                self.clipsNode.updatePresentationData(presentationData)
            }
        })
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.presentationDataDisposable?.dispose()
        self.linkDisposable?.dispose()
    }

    override public func loadDisplayNode() {
        self.displayNode = ClipsScreenNode(context: self.context)
        self.clipsNode.openComments = { [weak self] item in
            self?.openComments(item)
        }
        self.clipsNode.share = { [weak self] item in
            self?.share(item)
        }
        self.clipsNode.openMenu = { [weak self] item, sourceView in
            self?.openMenu(item, sourceView: sourceView)
        }
        self.clipsNode.openChannel = { [weak self] item in
            self?.openChannel(item)
        }
        self.displayNodeDidLoad()
    }

    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.clipsNode.containerLayoutUpdated(layout, transition: transition)
    }

    override public func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.clipsNode.setActive(true)
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.clipsNode.setActive(false)
    }

    // MARK: Actions

    /// The post's comments are in its channel's discussion: the post opens in the channel, where they are.
    private func openComments(_ item: ClipItem) {
        self.openPost(item)
    }

    private func openChannel(_ item: ClipItem) {
        guard let navigationController = self.navigationController as? NavigationController else {
            return
        }
        self.context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigationController, context: self.context, chatLocation: .peer(item.peer)))
    }

    private func openPost(_ item: ClipItem) {
        guard let navigationController = self.navigationController as? NavigationController else {
            return
        }
        self.context.sharedContext.navigateToChatController(NavigateToChatControllerParams(navigationController: navigationController, context: self.context, chatLocation: .peer(item.peer), subject: .message(id: .id(item.id), highlight: nil, timecode: nil, setupReply: false, cachedAnchor: true), showsUnreadChatsBackBadge: false))
    }

    private func share(_ item: ClipItem) {
        self.present(self.context.sharedContext.makeShareScreen(context: self.context, params: ShareControllerParams(subject: .messages([item.message._asMessage()]), showInChat: nil, externalShare: true, immediateExternalShare: false)), in: .window(.root))
    }

    private func toast(_ text: String) {
        self.present(UndoOverlayController(presentationData: self.presentationData, content: .info(title: nil, text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false }), in: .current)
    }

    /// The clip's menu, iOS 26's context menu out of "⋯": Share, Copy Link, Watch in Chats, Interesting / Not
    /// Interested (the News feed's words), Report.
    private func openMenu(_ item: ClipItem, sourceView: UIView) {
        let strings = self.presentationData.strings
        let icon: (String) -> ((PresentationTheme) -> UIImage?) = { name in
            return { theme in
                return generateTintedImage(image: UIImage(bundleImageName: name), color: theme.contextMenu.primaryColor)
            }
        }
        let items: [ContextMenuItem] = [
            .action(ContextMenuActionItem(text: strings.Conversation_ContextMenuShare, icon: icon("Chat/Context Menu/Share"), action: { [weak self] _, f in
                f(.default)
                Queue.mainQueue().after(0.25, {
                    self?.share(item)
                })
            })),
            .action(ContextMenuActionItem(text: strings.Conversation_ContextMenuCopyLink, icon: icon("Chat/Context Menu/Link"), action: { [weak self] _, f in
                f(.default)
                self?.copyLink(item)
            })),
            .action(ContextMenuActionItem(text: "Watch in Chats", icon: icon("Media Gallery/PictureInPictureButton"), action: { [weak self] _, f in
                f(.default)
                Queue.mainQueue().after(0.25, {
                    self?.watchInChats(item)
                })
            })),
            .separator,
            .action(ContextMenuActionItem(text: strings.News_Swipe_Interesting, icon: icon("Chat/Context Menu/ThumbsUp"), action: { [weak self] _, f in
                f(.default)
                Queue.mainQueue().after(0.25, {
                    self?.toast("You'll see more clips like this")
                })
            })),
            .action(ContextMenuActionItem(text: strings.News_Swipe_NotInterested, icon: icon("Chat/Context Menu/ThumbsDown"), action: { [weak self] _, f in
                f(.default)
                Queue.mainQueue().after(0.25, {
                    guard let self else {
                        return
                    }
                    self.toast(self.presentationData.strings.News_Feedback_Done_FewerLikeThis)
                    self.clipsNode.skipCurrent()
                })
            })),
            .separator,
            .action(ContextMenuActionItem(text: strings.Conversation_ContextMenuReport, icon: icon("Chat/Context Menu/Report"), action: { [weak self] _, f in
                f(.default)
                Queue.mainQueue().after(0.25, {
                    guard let self else {
                        return
                    }
                    self.toast(self.presentationData.strings.ReportPeer_AlertSuccess)
                })
            }))
        ]
        let contextController = makeContextController(presentationData: self.presentationData, source: .reference(ClipsContextReferenceContentSource(sourceView: sourceView)), items: .single(ContextController.Items(content: .list(items))), gesture: nil)
        self.presentInGlobalOverlay(contextController)
    }

    private func copyLink(_ item: ClipItem) {
        self.linkDisposable?.dispose()
        self.linkDisposable = (self.context.engine.messages.exportMessageLink(peerId: item.id.peerId, messageId: item.id)
        |> deliverOnMainQueue).start(next: { [weak self] link in
            guard let self, let link else {
                return
            }
            UIPasteboard.general.string = link
            self.toast(self.presentationData.strings.Conversation_LinkCopied)
        })
    }

    // MARK: Watch in Chats

    /// The clip goes on playing in Telegram's floating video window (`OverlayUniversalVideoNode`, the in-app picture
    /// in picture) while Chats opens. The window takes the same player content, so the video does not start again;
    /// its expand button brings the clip back to the feed.
    private func watchInChats(_ item: ClipItem) {
        let mediaManager = self.context.sharedContext.mediaManager
        if let overlayNode = self.overlayNode {
            mediaManager.overlayMediaManager.controller?.removeNode(overlayNode, customTransition: false)
        }
        let overlayNode = OverlayUniversalVideoNode(context: self.context, audioSession: mediaManager.audioSession, manager: mediaManager.universalVideoManager, content: clipVideoContent(item), expand: { [weak self] in
            self?.returnFromChats()
        }, close: {
        })
        overlayNode.canAttachContent = true
        self.overlayNode = overlayNode
        mediaManager.overlayMediaManager.controller?.addNode(overlayNode, customTransition: false)

        // Chats is the tab after Clips
        if let tabBarController = self.parent as? TabBarController, let index = tabBarController.controllers.firstIndex(where: { $0 === self }), index + 1 < tabBarController.controllers.count {
            tabBarController.selectedIndex = index + 1
        }
    }

    private func returnFromChats() {
        if let navigationController = self.navigationController as? NavigationController {
            navigationController.popToRoot(animated: true)
        }
        if let tabBarController = self.parent as? TabBarController, let index = tabBarController.controllers.firstIndex(where: { $0 === self }) {
            tabBarController.selectedIndex = index
        }
        if let overlayNode = self.overlayNode {
            self.context.sharedContext.mediaManager.overlayMediaManager.controller?.removeNode(overlayNode, customTransition: false)
            self.overlayNode = nil
        }
    }
}
