import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import ComponentFlow
import TelegramCore
import TelegramPresentationData
import AccountContext
import AvatarNode
import AppBundle
import UniversalMediaPlayer
import TelegramUniversalVideoContent
import GlassBackgroundComponent

/// The clip's player content. The page, the corner window ("Watch in Chats") and the gallery share it by id, so the
/// video manager hands one playing video from one to the other without starting it again.
func clipVideoContent(_ item: ClipItem) -> NativeVideoContent {
    return NativeVideoContent(
        id: .message(item.message.stableId, item.file.fileId),
        userLocation: .peer(item.message.id.peerId),
        fileReference: .message(message: MessageReference(item.message._asMessage()), media: item.file),
        streamVideo: .conservative,
        loopVideo: true,
        enableSound: true,
        fetchAutomatically: true,
        placeholderColor: .black,
        storeAfterDownload: nil
    )
}

/// A whole number the way the feed's counters show it: 948, 12.4K, 1.2M.
func clipCountString(_ value: Int) -> String {
    if value < 1000 {
        return "\(value)"
    }
    let (divisor, suffix): (Double, String) = value < 1_000_000 ? (1000.0, "K") : (1_000_000.0, "M")
    let scaled = Double(value) / divisor
    if scaled >= 100.0 {
        return "\(Int(scaled))\(suffix)"
    }
    let rounded = (scaled * 10.0).rounded(.down) / 10.0
    return rounded == rounded.rounded() ? "\(Int(rounded))\(suffix)" : String(format: "%.1f%@", rounded, suffix)
}

/// The video fills its frame: no controls and no status over it.
private final class ClipVideoDecoration: UniversalVideoDecoration {
    let backgroundNode: ASDisplayNode? = nil
    let contentContainerNode: ASDisplayNode
    let foregroundNode: ASDisplayNode? = nil

    private var contentNode: (ASDisplayNode & UniversalVideoContentNode)?
    private var validLayout: (size: CGSize, actualSize: CGSize)?

    init() {
        self.contentContainerNode = ASDisplayNode()
        self.contentContainerNode.backgroundColor = .black
    }

    func setStatus(_ status: Signal<MediaPlayerStatus?, NoError>) {
    }

    func updateContentNode(_ contentNode: (UniversalVideoContentNode & ASDisplayNode)?) {
        guard self.contentNode !== contentNode else {
            return
        }
        if let previous = self.contentNode, previous.supernode === self.contentContainerNode {
            previous.removeFromSupernode()
        }
        self.contentNode = contentNode
        if let contentNode {
            self.contentContainerNode.addSubnode(contentNode)
            if let validLayout = self.validLayout {
                contentNode.frame = CGRect(origin: CGPoint(), size: validLayout.size)
                contentNode.updateLayout(size: validLayout.size, actualSize: validLayout.actualSize, transition: .immediate)
            }
        }
    }

    func updateContentNodeSnapshot(_ snapshot: UIView?) {
    }

    func updateLayout(size: CGSize, actualSize: CGSize, transition: ContainedViewLayoutTransition) {
        self.validLayout = (size, actualSize)
        let bounds = CGRect(origin: CGPoint(), size: size)
        transition.updateFrame(node: self.contentContainerNode, frame: bounds)
        if let contentNode = self.contentNode {
            transition.updateFrame(node: contentNode, frame: bounds)
            contentNode.updateLayout(size: size, actualSize: actualSize, transition: transition)
        }
    }

    func tap() {
    }
}

/// One cell of the column: a glyph and its count under it, as the buttons beside a channel post show them
/// (`ChatMessageShareButton`), here in SF Rounded.
private final class ClipActionCell: UIControl {
    let iconView = UIImageView()
    let countLabel = UILabel()

    init(icon: UIImage?) {
        super.init(frame: CGRect())
        self.iconView.image = icon?.withRenderingMode(.alwaysTemplate)
        self.iconView.tintColor = .white
        self.iconView.contentMode = .scaleAspectFit
        self.iconView.isUserInteractionEnabled = false
        self.countLabel.font = Font.with(size: 13.0, design: .round, weight: .semibold)
        self.countLabel.textColor = .white
        self.countLabel.textAlignment = .center
        self.countLabel.isUserInteractionEnabled = false
        self.addSubview(self.iconView)
        self.addSubview(self.countLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 12 above the glyph, 7 from it to the count (the concept's cell: 52 × 70).
    func layout(size: CGSize, iconSize: CGSize) {
        let hasCount = !(self.countLabel.text ?? "").isEmpty
        let iconY: CGFloat = hasCount ? 12.0 : floor((size.height - iconSize.height) / 2.0)
        self.iconView.frame = CGRect(origin: CGPoint(x: floor((size.width - iconSize.width) / 2.0), y: iconY), size: iconSize)
        self.countLabel.frame = CGRect(x: 0.0, y: iconY + iconSize.height + 5.0, width: size.width, height: 16.0)
    }
}

/// One page of the feed: the clip on the whole screen, the column of actions on the right (like, comments, share,
/// "⋯") in one iOS glass capsule, the channel with Join and the post's text at the bottom.
final class ClipPageView: UIView {
    let item: ClipItem
    private let context: AccountContext
    private var presentationData: PresentationData

    private let videoContainer = UIView()
    private var videoNode: UniversalVideoNode?
    private let thumbnailBackground = UIView()
    private let topShade = CAGradientLayer()
    private let bottomShade = CAGradientLayer()

    private let column = GlassBackgroundView()
    private let likeCell: ClipActionCell
    private let commentsCell: ClipActionCell
    private let shareCell: ClipActionCell
    private let moreCell: ClipActionCell
    private var separators: [UIView] = []

    private let avatarNode = AvatarNode(font: avatarPlaceholderFont(size: 16.0))
    private let nameLabel = UILabel()
    private let subscribersLabel = UILabel()
    private let joinButton = GlassBackgroundView()
    private let joinLabel = UILabel()
    private let joinControl = UIControl()
    private let captionLabel = UILabel()
    private let metaLabel = UILabel()

    private var isLiked: Bool
    private var likeCount: Int
    private var isJoined: Bool
    private var isExpanded = false
    private var joinDisposable: Disposable?
    private var validSize: CGSize?
    private var topInset: CGFloat = 0.0
    private var bottomInset: CGFloat = 0.0

    var openComments: ((ClipItem) -> Void)?
    var share: ((ClipItem) -> Void)?
    var openMenu: ((ClipItem, UIView) -> Void)?
    var openChannel: ((ClipItem) -> Void)?

    init(context: AccountContext, presentationData: PresentationData, item: ClipItem) {
        self.context = context
        self.presentationData = presentationData
        self.item = item

        var likes = 0
        var liked = false
        var comments = 0
        var shares = 0
        var views = 0
        for attribute in item.message.attributes {
            if let attribute = attribute as? ReactionsMessageAttribute {
                for reaction in attribute.reactions {
                    likes += Int(reaction.count)
                    if reaction.chosenOrder != nil {
                        liked = true
                    }
                }
            } else if let attribute = attribute as? ReplyThreadMessageAttribute {
                comments = Int(attribute.count)
            } else if let attribute = attribute as? ForwardCountMessageAttribute {
                shares = attribute.count
            } else if let attribute = attribute as? ViewCountMessageAttribute {
                views = attribute.count
            }
        }
        self.isLiked = liked
        self.likeCount = likes
        if case let .channel(channel) = item.peer {
            self.isJoined = channel.participationStatus == .member
        } else {
            self.isJoined = true
        }

        self.likeCell = ClipActionCell(icon: UIImage(bundleImageName: "Media Gallery/InlineLike"))
        self.commentsCell = ClipActionCell(icon: UIImage(bundleImageName: "Chat/Message/FreeRepliesIcon"))
        self.shareCell = ClipActionCell(icon: UIImage(bundleImageName: "Chat/Message/ShareIcon"))
        self.moreCell = ClipActionCell(icon: generateImage(CGSize(width: 26.0, height: 6.0), rotatedContext: { size, context in
            context.clear(CGRect(origin: CGPoint(), size: size))
            context.setFillColor(UIColor.white.cgColor)
            for i in 0 ..< 3 {
                context.fillEllipse(in: CGRect(x: CGFloat(i) * 10.0, y: 0.0, width: 6.0, height: 6.0))
            }
        }))

        super.init(frame: CGRect())

        self.backgroundColor = .black
        self.clipsToBounds = true

        self.videoContainer.clipsToBounds = true
        self.addSubview(self.videoContainer)

        self.topShade.colors = [UIColor(white: 0.0, alpha: 0.4).cgColor, UIColor(white: 0.0, alpha: 0.0).cgColor]
        self.bottomShade.colors = [UIColor(white: 0.0, alpha: 0.0).cgColor, UIColor(white: 0.0, alpha: 0.62).cgColor]
        self.layer.addSublayer(self.topShade)
        self.layer.addSublayer(self.bottomShade)

        self.addSubview(self.column)
        for cell in [self.likeCell, self.commentsCell, self.shareCell, self.moreCell] {
            self.column.contentView.addSubview(cell)
        }
        for _ in 0 ..< 3 {
            let separator = UIView()
            separator.backgroundColor = UIColor(white: 1.0, alpha: 0.15)
            self.separators.append(separator)
            self.column.contentView.addSubview(separator)
        }
        self.likeCell.countLabel.text = clipCountString(likes)
        self.commentsCell.countLabel.text = clipCountString(comments)
        self.shareCell.countLabel.text = clipCountString(shares)
        self.updateLikeAppearance(animated: false)

        self.likeCell.addTarget(self, action: #selector(self.likePressed), for: .touchUpInside)
        self.commentsCell.addTarget(self, action: #selector(self.commentsPressed), for: .touchUpInside)
        self.shareCell.addTarget(self, action: #selector(self.sharePressed), for: .touchUpInside)
        self.moreCell.addTarget(self, action: #selector(self.morePressed), for: .touchUpInside)

        self.addSubview(self.avatarNode.view)
        self.avatarNode.setPeer(context: context, theme: presentationData.theme, peer: item.peer, displayDimensions: CGSize(width: 36.0, height: 36.0))
        let avatarTap = UITapGestureRecognizer(target: self, action: #selector(self.channelPressed))
        self.avatarNode.view.addGestureRecognizer(avatarTap)

        self.nameLabel.font = Font.semibold(15.0)
        self.nameLabel.textColor = .white
        self.nameLabel.text = item.peer.compactDisplayTitle
        self.addSubview(self.nameLabel)

        self.subscribersLabel.font = Font.regular(13.0)
        self.subscribersLabel.textColor = UIColor(white: 1.0, alpha: 0.7)
        if let subscribers = item.subscribers {
            self.subscribersLabel.text = presentationData.strings.Conversation_StatusSubscribers(Int32(subscribers))
        }
        self.addSubview(self.subscribersLabel)

        // Join as plain glass with Telegram's word; once joined only the text changes
        self.joinLabel.font = Font.semibold(15.0)
        self.joinLabel.textColor = .white
        self.joinLabel.textAlignment = .center
        self.joinLabel.text = presentationData.strings.Channel_JoinChannel
        self.joinButton.contentView.addSubview(self.joinLabel)
        self.joinButton.isHidden = self.isJoined
        self.addSubview(self.joinButton)
        self.joinControl.addTarget(self, action: #selector(self.joinPressed), for: .touchUpInside)
        self.joinButton.contentView.addSubview(self.joinControl)

        self.captionLabel.font = Font.regular(16.0)
        self.captionLabel.textColor = .white
        self.captionLabel.numberOfLines = 2
        self.captionLabel.text = item.message.text
        self.captionLabel.isUserInteractionEnabled = true
        self.captionLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.captionPressed)))
        self.addSubview(self.captionLabel)

        // the views and the date, only while the text is open
        self.metaLabel.font = Font.regular(13.0)
        self.metaLabel.textColor = UIColor(white: 1.0, alpha: 0.6)
        let date = DateFormatter.localizedString(from: Date(timeIntervalSince1970: Double(item.message.timestamp)), dateStyle: .medium, timeStyle: .short)
        self.metaLabel.text = "\(clipCountString(views)) views · \(date)"
        self.metaLabel.alpha = 0.0
        self.addSubview(self.metaLabel)

        for label in [self.nameLabel, self.subscribersLabel, self.captionLabel, self.metaLabel] {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.3
            label.layer.shadowRadius = 3.0
            label.layer.shadowOffset = CGSize(width: 0.0, height: 1.0)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.joinDisposable?.dispose()
    }

    // MARK: Playback

    enum Playback {
        /// No player: the page is far from the one on screen.
        case none
        /// A player, paused: the page is next to the one on screen.
        case prepared
        /// The page on screen: plays with sound, looping.
        case playing
    }

    func setPlayback(_ playback: Playback) {
        switch playback {
        case .none:
            if let videoNode = self.videoNode {
                videoNode.canAttachContent = false
                videoNode.view.removeFromSuperview()
                self.videoNode = nil
            }
        case .prepared, .playing:
            let videoNode: UniversalVideoNode
            if let current = self.videoNode {
                videoNode = current
            } else {
                videoNode = makeEmbeddedUniversalVideoNode(context: self.context, decoration: ClipVideoDecoration(), content: clipVideoContent(self.item))
                videoNode.isUserInteractionEnabled = false
                self.videoNode = videoNode
                self.videoContainer.addSubview(videoNode.view)
                videoNode.canAttachContent = true
                self.layoutVideo()
            }
            if case .playing = playback {
                videoNode.playOnceWithSound(playAndRecord: false, actionAtEnd: .loop)
            } else {
                videoNode.pause()
            }
        }
    }

    /// The video fills the page: aspect-filled, its sides cut on a 9:16 clip.
    private func layoutVideo() {
        guard let size = self.validSize, let videoNode = self.videoNode else {
            return
        }
        let dimensions = self.item.file.dimensions?.cgSize ?? CGSize(width: 9.0, height: 16.0)
        let fill = dimensions.aspectFilled(size)
        let frame = CGRect(origin: CGPoint(x: floor((size.width - fill.width) / 2.0), y: floor((size.height - fill.height) / 2.0)), size: fill)
        videoNode.frame = frame
        videoNode.updateLayout(size: fill, transition: .immediate)
    }

    // MARK: Layout

    func update(size: CGSize, topInset: CGFloat, bottomInset: CGFloat) {
        self.validSize = size
        self.topInset = topInset
        self.bottomInset = bottomInset
        self.videoContainer.frame = CGRect(origin: CGPoint(), size: size)
        self.layoutVideo()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.topShade.frame = CGRect(x: 0.0, y: 0.0, width: size.width, height: topInset + 100.0)
        self.bottomShade.frame = CGRect(x: 0.0, y: size.height * 0.52, width: size.width, height: size.height * 0.48)
        CATransaction.commit()

        let sideInset: CGFloat = 16.0
        let textBottom = size.height - bottomInset - 16.0

        // the post's text: two lines, or the whole of it with its views and date when tapped (it grows upward)
        let textWidth = size.width - sideInset * 2.0 - 70.0
        self.captionLabel.numberOfLines = self.isExpanded ? 0 : 2
        let textSize = self.captionLabel.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        let metaHeight: CGFloat = self.isExpanded ? 24.0 : 0.0
        let textY = textBottom - metaHeight - textSize.height
        self.captionLabel.frame = CGRect(x: sideInset, y: textY, width: textWidth, height: textSize.height)
        self.metaLabel.frame = CGRect(x: sideInset, y: textBottom - 18.0, width: textWidth, height: 18.0)

        // the channel: its picture, name and subscribers, and Join after them
        let rowY = textY - 12.0 - 40.0
        self.avatarNode.frame = CGRect(x: sideInset, y: rowY + 2.0, width: 36.0, height: 36.0)
        self.avatarNode.updateSize(size: CGSize(width: 36.0, height: 36.0))
        let nameSize = self.nameLabel.sizeThatFits(CGSize(width: size.width, height: 20.0))
        let subscribersSize = self.subscribersLabel.sizeThatFits(CGSize(width: size.width, height: 18.0))
        self.nameLabel.frame = CGRect(x: sideInset + 44.0, y: rowY + 1.0, width: min(nameSize.width, size.width * 0.45), height: 20.0)
        self.subscribersLabel.frame = CGRect(x: sideInset + 44.0, y: rowY + 21.0, width: min(subscribersSize.width, size.width * 0.45), height: 17.0)
        let joinWidth = ceil(("Joined" as NSString).size(withAttributes: [.font: Font.semibold(15.0)]).width) + 40.0
        let joinX = sideInset + 44.0 + max(self.nameLabel.frame.width, self.subscribersLabel.frame.width) + 14.0
        let joinSize = CGSize(width: joinWidth, height: 40.0)
        self.joinButton.frame = CGRect(origin: CGPoint(x: joinX, y: rowY), size: joinSize)
        self.joinButton.update(size: joinSize, cornerRadius: 20.0, isDark: true, tintColor: .init(kind: .panel), transition: .immediate)
        self.joinLabel.frame = CGRect(origin: CGPoint(), size: joinSize)
        self.joinControl.frame = CGRect(origin: CGPoint(), size: joinSize)

        // the column: like, comments, share in 70-pt cells and "⋯" in a 52-pt one, its bottom over the channel's row
        let columnWidth: CGFloat = 52.0
        let cellHeight: CGFloat = 70.0
        let moreHeight: CGFloat = 52.0
        let columnHeight = cellHeight * 3.0 + moreHeight
        let columnFrame = CGRect(x: size.width - 12.0 - columnWidth, y: rowY - 24.0 - columnHeight, width: columnWidth, height: columnHeight)
        self.column.frame = columnFrame
        self.column.update(size: columnFrame.size, cornerRadius: columnWidth / 2.0, isDark: true, tintColor: .init(kind: .panel), transition: .immediate)
        let icons: [CGSize] = [CGSize(width: 27.0, height: 24.0), CGSize(width: 22.5, height: 22.5), CGSize(width: 26.0, height: 22.0)]
        for (i, cell) in [self.likeCell, self.commentsCell, self.shareCell].enumerated() {
            let frame = CGRect(x: 0.0, y: CGFloat(i) * cellHeight, width: columnWidth, height: cellHeight)
            cell.frame = frame
            cell.layout(size: frame.size, iconSize: icons[i])
        }
        self.moreCell.frame = CGRect(x: 0.0, y: cellHeight * 3.0, width: columnWidth, height: moreHeight)
        self.moreCell.layout(size: self.moreCell.frame.size, iconSize: CGSize(width: 26.0, height: 6.0))
        for (i, separator) in self.separators.enumerated() {
            separator.frame = CGRect(x: 12.0, y: CGFloat(i + 1) * cellHeight, width: columnWidth - 24.0, height: UIScreenPixel)
        }
    }

    // MARK: Actions

    private func updateLikeAppearance(animated: Bool) {
        self.likeCell.iconView.tintColor = self.isLiked ? UIColor(rgb: 0xff3b4f) : .white
        self.likeCell.countLabel.text = clipCountString(self.likeCount)
        if animated {
            // it gives under the finger, springs past its size and settles
            let layer = self.likeCell.iconView.layer
            layer.animateScale(from: 0.86, to: 1.0, duration: 0.5, timingFunction: kCAMediaTimingFunctionSpring)
        }
    }

    @objc private func likePressed() {
        self.isLiked = !self.isLiked
        self.likeCount = max(0, self.likeCount + (self.isLiked ? 1 : -1))
        self.updateLikeAppearance(animated: true)
        self.context.engine.messages.setMessageReactions(ids: [self.item.id], reactions: self.isLiked ? [.builtin("❤")] : [])
    }

    @objc private func commentsPressed() {
        self.openComments?(self.item)
    }

    @objc private func sharePressed() {
        self.share?(self.item)
    }

    @objc private func morePressed() {
        self.openMenu?(self.item, self.moreCell)
    }

    @objc private func channelPressed() {
        self.openChannel?(self.item)
    }

    @objc private func joinPressed() {
        guard !self.isJoined else {
            return
        }
        self.isJoined = true
        // only the text changes: it rolls up into "Joined"
        let roll = CATransition()
        roll.type = .push
        roll.subtype = .fromTop
        roll.duration = 0.3
        self.joinLabel.layer.add(roll, forKey: "roll")
        self.joinLabel.text = "Joined"
        self.joinDisposable = self.context.engine.peers.joinChannel(peerId: self.item.peer.id, hash: nil).start()
    }

    @objc private func captionPressed() {
        guard let size = self.validSize else {
            return
        }
        self.isExpanded = !self.isExpanded
        UIView.animate(withDuration: 0.4, delay: 0.0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: {
            self.metaLabel.alpha = self.isExpanded ? 1.0 : 0.0
            self.update(size: size, topInset: self.topInset, bottomInset: self.bottomInset)
        }, completion: nil)
    }
}
