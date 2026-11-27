import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import ComponentFlow
import TelegramCore
import TelegramPresentationData
import AccountContext
import GlassBackgroundComponent

/// For you | Added at the top, as the News tab's switch: one glass capsule, a lens under the chosen title.
private final class ClipsSegmentsView: UIView {
    private let glass = GlassBackgroundView()
    private let lens = UIView()
    private let labels: [UILabel] = [UILabel(), UILabel()]
    private(set) var selected = 0
    var onSelect: ((Int) -> Void)?

    init(titles: [String]) {
        super.init(frame: CGRect())
        self.addSubview(self.glass)
        self.lens.backgroundColor = UIColor(white: 1.0, alpha: 0.16)
        self.glass.contentView.addSubview(self.lens)
        for (i, label) in self.labels.enumerated() {
            label.text = titles[i]
            label.font = Font.semibold(15.0)
            label.textAlignment = .center
            label.isUserInteractionEnabled = true
            label.tag = i
            label.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.tapped(_:))))
            self.glass.contentView.addSubview(label)
        }
        self.updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let index = recognizer.view?.tag, index != self.selected else {
            return
        }
        self.setSelected(index, animated: true)
        self.onSelect?(index)
    }

    func setSelected(_ index: Int, animated: Bool) {
        self.selected = index
        if animated {
            UIView.animate(withDuration: 0.4, delay: 0.0, usingSpringWithDamping: 1.0, initialSpringVelocity: 0.0, options: [.beginFromCurrentState], animations: {
                self.layoutLens()
                self.updateColors()
            }, completion: nil)
        } else {
            self.layoutLens()
            self.updateColors()
        }
    }

    private func updateColors() {
        for (i, label) in self.labels.enumerated() {
            label.textColor = i == self.selected ? .white : UIColor(white: 1.0, alpha: 0.62)
        }
    }

    private func layoutLens() {
        let half = (self.bounds.width - 8.0) / 2.0
        self.lens.frame = CGRect(x: 4.0 + CGFloat(self.selected) * half, y: 4.0, width: half, height: self.bounds.height - 8.0)
        self.lens.layer.cornerRadius = (self.bounds.height - 8.0) / 2.0
    }

    func update(size: CGSize) {
        self.glass.frame = CGRect(origin: CGPoint(), size: size)
        self.glass.update(size: size, cornerRadius: size.height / 2.0, isDark: true, tintColor: .init(kind: .panel), transition: .immediate)
        let half = (size.width - 8.0) / 2.0
        for (i, label) in self.labels.enumerated() {
            label.frame = CGRect(x: 4.0 + CGFloat(i) * half, y: 4.0, width: half, height: size.height - 8.0)
        }
        self.layoutLens()
    }
}

/// The Clips tab's content: a vertical pager of clips, one to a screen, the one on screen playing with sound and the
/// ones next to it ready; For you | Added over it.
final class ClipsScreenNode: ASDisplayNode, UIScrollViewDelegate {
    private let context: AccountContext
    private var presentationData: PresentationData

    private var pager: UIScrollView?
    private var segments: ClipsSegmentsView?
    private var emptyLabel: UILabel?
    private var feeds: [Int: ClipsFeed] = [:]
    private var selectedFeed = 0
    private var items: [ClipItem] = []
    private var pages: [EngineMessage.Id: ClipPageView] = [:]
    private var currentIndex = 0
    private var validLayout: ContainerViewLayout?
    private var isActive = false

    var openComments: ((ClipItem) -> Void)?
    var share: ((ClipItem) -> Void)?
    var openMenu: ((ClipItem, UIView) -> Void)?
    var openChannel: ((ClipItem) -> Void)?

    init(context: AccountContext) {
        self.context = context
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        super.init()
        self.backgroundColor = .black
    }

    override func didLoad() {
        super.didLoad()

        let pager = UIScrollView()
        pager.isPagingEnabled = true
        pager.showsVerticalScrollIndicator = false
        pager.contentInsetAdjustmentBehavior = .never
        pager.alwaysBounceVertical = true
        pager.decelerationRate = .fast
        pager.delegate = self
        self.view.addSubview(pager)
        self.pager = pager

        let emptyLabel = UILabel()
        emptyLabel.font = Font.regular(15.0)
        emptyLabel.textColor = UIColor(white: 1.0, alpha: 0.6)
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true
        self.view.addSubview(emptyLabel)
        self.emptyLabel = emptyLabel

        let strings = self.presentationData.strings
        let segments = ClipsSegmentsView(titles: [strings.News_Segment_ForYou, strings.News_Segment_Added])
        segments.onSelect = { [weak self] index in
            self?.selectFeed(index)
        }
        self.view.addSubview(segments)
        self.segments = segments

        self.selectFeed(0)
    }

    func updatePresentationData(_ presentationData: PresentationData) {
        self.presentationData = presentationData
    }

    private func feed(_ index: Int) -> ClipsFeed {
        if let feed = self.feeds[index] {
            return feed
        }
        let feed = ClipsFeed(context: self.context, source: index == 0 ? .forYou : .added)
        feed.updated = { [weak self, weak feed] in
            guard let self, let feed, self.feeds[self.selectedFeed] === feed else {
                return
            }
            self.setItems(feed.items, isLoading: feed.isLoading)
        }
        self.feeds[index] = feed
        return feed
    }

    /// For you → Added: the clips change through a fade, the new feed starts at its first clip.
    private func selectFeed(_ index: Int) {
        self.selectedFeed = index
        let feed = self.feed(index)
        if let pager = self.pager, !self.items.isEmpty {
            let snapshot = pager.snapshotView(afterScreenUpdates: false)
            if let snapshot {
                snapshot.frame = pager.frame
                self.view.insertSubview(snapshot, aboveSubview: pager)
                snapshot.layer.animateAlpha(from: 1.0, to: 0.0, duration: 0.3, removeOnCompletion: false, completion: { [weak snapshot] _ in
                    snapshot?.removeFromSuperview()
                })
            }
        }
        self.setItems(feed.items, isLoading: feed.isLoading, reset: true)
    }

    private func setItems(_ items: [ClipItem], isLoading: Bool, reset: Bool = false) {
        let currentId = reset ? nil : (self.currentIndex < self.items.count ? self.items[self.currentIndex].id : nil)
        self.items = items
        let ids = Set(items.map(\.id))
        for (id, page) in self.pages where !ids.contains(id) {
            page.setPlayback(.none)
            page.removeFromSuperview()
            self.pages[id] = nil
        }
        if let currentId, let index = items.firstIndex(where: { $0.id == currentId }) {
            self.currentIndex = index
        } else {
            self.currentIndex = 0
            self.pager?.contentOffset = CGPoint()
        }
        if let emptyLabel = self.emptyLabel {
            emptyLabel.isHidden = isLoading || !items.isEmpty
            emptyLabel.text = self.selectedFeed == 0 ? "Clips from channels will show here." : "Videos from the channels you follow will show here."
        }
        if let layout = self.validLayout {
            self.containerLayoutUpdated(layout, transition: .immediate)
        }
    }

    func setActive(_ active: Bool) {
        self.isActive = active
        self.updatePages()
    }

    var currentItem: ClipItem? {
        return self.currentIndex < self.items.count ? self.items[self.currentIndex] : nil
    }

    /// Not Interested: on to the next clip.
    func skipCurrent() {
        guard let pager = self.pager, self.currentIndex + 1 < self.items.count else {
            return
        }
        pager.setContentOffset(CGPoint(x: 0.0, y: CGFloat(self.currentIndex + 1) * pager.bounds.height), animated: true)
    }

    func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        self.validLayout = layout
        guard let pager = self.pager else {
            return
        }
        let size = layout.size
        pager.frame = CGRect(origin: CGPoint(), size: size)
        pager.contentSize = CGSize(width: size.width, height: size.height * CGFloat(max(self.items.count, 1)))
        let offset = CGPoint(x: 0.0, y: CGFloat(self.currentIndex) * size.height)
        if abs(pager.contentOffset.y - offset.y) > 1.0 && !pager.isDragging && !pager.isDecelerating {
            pager.contentOffset = offset
        }

        let topInset = layout.statusBarHeight ?? 0.0
        let segmentsSize = CGSize(width: 228.0, height: 44.0)
        self.segments?.frame = CGRect(origin: CGPoint(x: floor((size.width - segmentsSize.width) / 2.0), y: topInset + 10.0), size: segmentsSize)
        self.segments?.update(size: segmentsSize)
        self.emptyLabel?.frame = CGRect(x: 32.0, y: floor(size.height / 2.0) - 40.0, width: size.width - 64.0, height: 80.0)
        self.updatePages()
    }

    /// Pages within one of the one on screen exist; it plays, its neighbours are ready, the rest are let go.
    private func updatePages() {
        guard let pager = self.pager, let layout = self.validLayout else {
            return
        }
        let size = layout.size
        let topInset = layout.statusBarHeight ?? 0.0
        let bottomInset = layout.intrinsicInsets.bottom
        for (index, item) in self.items.enumerated() {
            let distance = abs(index - self.currentIndex)
            if distance > 1 {
                if let page = self.pages[item.id] {
                    page.setPlayback(.none)
                    page.removeFromSuperview()
                    self.pages[item.id] = nil
                }
                continue
            }
            let page: ClipPageView
            if let current = self.pages[item.id] {
                page = current
            } else {
                page = ClipPageView(context: self.context, presentationData: self.presentationData, item: item)
                page.openComments = { [weak self] item in
                    self?.openComments?(item)
                }
                page.share = { [weak self] item in
                    self?.share?(item)
                }
                page.openMenu = { [weak self] item, sourceView in
                    self?.openMenu?(item, sourceView)
                }
                page.openChannel = { [weak self] item in
                    self?.openChannel?(item)
                }
                self.pages[item.id] = page
                pager.addSubview(page)
            }
            page.frame = CGRect(x: 0.0, y: CGFloat(index) * size.height, width: size.width, height: size.height)
            page.update(size: size, topInset: topInset, bottomInset: bottomInset)
            page.setPlayback(distance == 0 && self.isActive ? .playing : .prepared)
        }
    }

    // MARK: UIScrollViewDelegate

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        self.pageSettled(scrollView)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        self.pageSettled(scrollView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            self.pageSettled(scrollView)
        }
    }

    private func pageSettled(_ scrollView: UIScrollView) {
        let height = max(scrollView.bounds.height, 1.0)
        let index = max(0, min(self.items.count - 1, Int((scrollView.contentOffset.y / height).rounded())))
        if index != self.currentIndex {
            self.currentIndex = index
            self.updatePages()
        }
    }
}
