# Clips for Telegram iOS

Short videos from channels in a tab of their own, right before Chats. Swipe through the clips one screen at a time, like a clip, open its comments, share it or join its channel without leaving the video. When a friend writes, send the clip to a small window over your chats and keep watching while you talk.

[![The Clips tab: a channel's video on the whole screen, For you and Added at the top, like, comments, share and more on the right, the channel with Join at the bottom](Media/preview.png)](Media/demo.mp4)

▶︎ [Media/demo.mp4](Media/demo.mp4) — the concept, animated (35 s).

## Why

Channels already post a lot of vertical video, but in the app every clip sits in its own channel's history, and there is nowhere to watch them one after another. Short videos are what most people watch every day, so they leave Telegram for that.

Clips gathers channel videos into one feed next to the chats. A good clip reaches people who do not follow its channel yet, and they can join it from the video itself, which gives small channels a way to grow that is not reposts or ads.

## What it does

- **A Clips tab before Chats.** It stands where Telegram puts its own News tab, with a glyph in the family of News's: a video card with a play triangle cut out of it and the next clip as a narrow strip on its left.
- **For you and Added.** The switch at the top uses the News tab's words. For you shows the latest videos of the channels Telegram recommends, one channel after another. Added shows the videos of the channels you follow, built on the device the way the News tab's Added feed is.
- **One clip to a screen.** Swipe up for the next one. The clip on screen plays with its sound and loops, the ones next to it are ready, the rest are let go.
- **The column on the right.** One iOS glass capsule with the post's like, comments and share counts. Like sets a ❤ reaction on the post, comments opens the post in its channel, share opens Telegram's share sheet, "⋯" opens the clip's menu.
- **The channel at the bottom.** Its picture, name and subscribers, and Join as plain glass with Telegram's word; once joined only the text rolls to "Joined". The post's text shows two lines; a tap opens all of it with the views and the date.
- **The clip's menu.** iOS 26's context menu out of "⋯": Share, Copy Link, Watch in Chats, Interesting, Not Interested (it moves on to the next clip) and Report. Each answer is confirmed by Telegram's toast.
- **Watch in Chats.** The clip moves into Telegram's own floating video window and Chats opens. The video does not start again: the window takes over the same player. Its expand button brings the clip back to the feed.

## How it works

| Piece | Where |
| --- | --- |
| The tab, its glyph, the clip's menu, share, comments, Watch in Chats | `ClipsScreen.swift` (new) |
| The pager, For you and Added | `ClipsScreenNode.swift` (new) |
| One clip's page: the video, the column, the channel, the text | `ClipPageView.swift` (new) |
| The two feeds | `ClipsFeed.swift` (new) |
| The tab before Chats | `TelegramRootController.swift` |
| A player for a screen that does not reach Postbox | `OverlayUniversalVideoNode.swift` |

- **The feeds.** Added reuses the News tab's device-built feed, `AddedFeedContext` with the `.localChannels` source, and keeps the posts that carry a plain video (not a round video or a GIF). For you takes `recommendedChannels(peerId: nil)` and the latest videos of each channel through `searchMessages` with the video tag, interleaved so that no channel fills the feed.
- **Playback.** Every clip is a `NativeVideoContent` keyed by its message, streamed and looping. The page and the floating window use the same content, so `UniversalVideoManager` hands the playing video from one to the other instead of starting it again; when the window closes, the page takes it back. The video is laid out aspect-filled, so a 9:16 clip fills the screen.
- **Postbox.** New code may not reach Postbox (`PostboxImportCheck`), so the page's player node is made by a small factory, `makeEmbeddedUniversalVideoNode`, next to `OverlayUniversalVideoNode` in a file that is already allowed to pass the account's handle on. Nothing is added to the allow lists.
- **Reused from the app.** The News tab's switch and feedback words (`News.Segment.*`, `News.Swipe.*`, `News.Feedback.Done.FewerLikeThis`), `Channel.JoinChannel`, iOS glass (`GlassBackgroundView`), the context menu (`makeContextController`), the toast (`UndoOverlayController`), the floating video window (`OverlayUniversalVideoNode`), the share sheet, the reactions API (`setMessageReactions`) and `joinChannel`.
- **Storage.** Nothing is stored. A production version would rank clips on the server and remember Interesting and Not Interested there.

## Repository

| Path | What |
| --- | --- |
| `changes.patch` | The whole feature as one patch for Telegram-iOS: 8 files, +1243 −0 |
| `Sources/` | The new files from the patch, for reading |
| `Media/demo.mp4` | The concept, animated |

## Changes

| File | Change |
| --- | --- |
| `submodules/TelegramUI/Components/Clips/ClipsScreen/` | The new module: the screen, the pager, the page, the feeds |
| `submodules/TelegramUI/Sources/TelegramRootController.swift` | The Clips tab before Chats |
| `submodules/TelegramUI/BUILD` | TelegramUI depends on ClipsScreen |
| `submodules/TelegramUniversalVideoContent/Sources/OverlayUniversalVideoNode.swift` | `makeEmbeddedUniversalVideoNode`, the player factory |

## Trying it

This is a change to the Telegram-iOS source tree, not a standalone app. Apply the patch to a checkout of [TelegramMessenger/Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) (made against `master` at `24638bc69b`, November 2026) and build the app as usual:

```sh
git apply changes.patch
```

Open the Clips tab, before Chats. Added shows videos once you follow channels that post them.

## Limitations

- **Not run on a device.** The whole app builds for the simulator with the patch. The feed itself was not tried in a running app: it needs a logged-in account that follows channels with videos.
- **For you is a stand-in.** It is the latest videos of recommended channels, not a ranked feed. Interesting and Not Interested show their toast and Not Interested moves on, but nothing is remembered. Report shows a confirmation instead of Telegram's report flow.
- **Comments open the post in its channel.** The demo's comments over the clip, typed and sent there, are the concept's animation and are not in the code. Neither are the dark tab bar over the clips, the Clips tab's arrival and the animated like.
- **Watch in Chats uses Telegram's floating video window** with its own controls. The demo's small window in the top-right corner, and swiping clips inside it, are not in the code.
- **Words.** "Clips", "Watch in Chats", "Joined" and "You'll see more clips like this" are English literals. A production version would add them to the localization.

## License

Telegram-iOS is distributed under the GNU General Public License v2.0, and so is this patch. See [LICENSE](LICENSE).
