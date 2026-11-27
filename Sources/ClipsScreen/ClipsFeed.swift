import Foundation
import SwiftSignalKit
import TelegramCore
import AccountContext

/// One clip: a channel post's video, with the channel it comes from.
struct ClipItem {
    let message: EngineMessage
    let file: TelegramMediaFile
    let peer: EnginePeer
    let subscribers: Int?

    var id: EngineMessage.Id {
        return self.message.id
    }
}

/// The post's video if it has one a feed can show: a plain video, not a round one or a GIF.
func clipVideoFile(_ message: EngineMessage) -> TelegramMediaFile? {
    for media in message.media {
        if let file = media as? TelegramMediaFile, file.isVideo, !file.isInstantVideo, !file.isAnimated {
            return file
        }
    }
    return nil
}

/// The two feeds of the Clips tab, as in News: For you and Added.
///
/// - Added is built on the device from the channels the user follows, the way the News tab's Added feed is
///   (`AddedFeedContext`, `.localChannels`): their posts, newest first, keeping those with a video.
/// - For you takes the channels Telegram recommends (`recommendedChannels(peerId: nil)`) and the latest videos each of
///   them posted (`searchMessages` with the video tag), one channel after another so no channel fills the feed.
///   A production feed would rank clips on the server.
final class ClipsFeed {
    enum Source {
        case forYou
        case added
    }

    private(set) var items: [ClipItem] = []
    private(set) var isLoading = true
    var updated: (() -> Void)?

    private let addedFeed: AddedFeedContext?
    private var disposable: Disposable?

    init(context: AccountContext, source: Source) {
        let engine = context.engine
        let signal: Signal<[ClipItem], NoError>
        switch source {
        case .added:
            let feed = engine.feed.addedFeedContext(filterId: 0, source: .localChannels)
            self.addedFeed = feed
            let ids = feed.state
            |> map { state -> [EngineMessage.Id] in
                return state.entries.flatMap(\.messageIds)
            }
            |> distinctUntilChanged
            signal = ids
            |> mapToSignal { ids -> Signal<[EngineMessage], NoError> in
                return engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.Messages(ids: Set(ids)))
                |> map { messages -> [EngineMessage] in
                    return ids.compactMap { messages[$0] }
                }
            }
            |> mapToSignal { messages -> Signal<[ClipItem], NoError> in
                let posts = messages.filter { clipVideoFile($0) != nil }
                let peerIds = Array(Set(posts.map(\.id.peerId)))
                return engine.data.get(EngineDataMap(peerIds.map(TelegramEngine.EngineData.Item.Peer.ParticipantCount.init(id:))))
                |> map { counts -> [ClipItem] in
                    return posts.compactMap { message -> ClipItem? in
                        guard let file = clipVideoFile(message), let peer = message.enginePeers[message.id.peerId] else {
                            return nil
                        }
                        return ClipItem(message: message, file: file, peer: peer, subscribers: counts[message.id.peerId] ?? nil)
                    }
                }
            }
        case .forYou:
            self.addedFeed = nil
            signal = engine.peers.recommendedChannels(peerId: nil)
            |> take(1)
            |> mapToSignal { recommended -> Signal<[ClipItem], NoError> in
                guard let recommended, !recommended.channels.isEmpty else {
                    return .single([])
                }
                let searches = recommended.channels.prefix(12).map { channel -> Signal<[ClipItem], NoError> in
                    return engine.messages.searchMessages(location: .peer(peerId: channel.peer.id, fromId: nil, tags: .video, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "", state: nil, limit: 4)
                    |> take(1)
                    |> map { result, _ -> [ClipItem] in
                        return result.messages.compactMap { value -> ClipItem? in
                            let message = EngineMessage(value)
                            guard let file = clipVideoFile(message) else {
                                return nil
                            }
                            return ClipItem(message: message, file: file, peer: channel.peer, subscribers: Int(channel.subscribers))
                        }
                    }
                }
                return combineLatest(Array(searches))
                |> map { lists -> [ClipItem] in
                    // one clip of each channel in turn
                    var result: [ClipItem] = []
                    let longest = lists.map(\.count).max() ?? 0
                    for i in 0 ..< longest {
                        for list in lists where i < list.count {
                            result.append(list[i])
                        }
                    }
                    return result
                }
            }
        }
        self.disposable = (signal
        |> deliverOnMainQueue).start(next: { [weak self] items in
            guard let self else {
                return
            }
            self.items = items
            self.isLoading = false
            self.updated?()
        })
    }

    deinit {
        self.disposable?.dispose()
    }
}
