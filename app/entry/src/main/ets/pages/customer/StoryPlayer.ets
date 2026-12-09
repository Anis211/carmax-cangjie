import { media } from '@kit.MediaKit';
import { authHeaders, serverUrl } from '../../core/ApiClient';
import { CAPTION_SIZE, PAGE_PADDING } from '../../core/Theme';
import { StoryItem, StoryStart } from '../../components/HomeShowcase';
import { http } from '@kit.NetworkKit';

async function markViewed(story: StoryItem): Promise<void> {
  const client = http.createHttp();
  try {
    await client.request(serverUrl(`/api/account/stories/${story.id}/view`),
      { method: http.RequestMethod.POST, header: authHeaders() });
  } catch (e) {
  } finally {
    client.destroy();
  }
}

@Component
export struct StoryPlayer {
  @Consume('nav') nav: NavPathStack;
  @Prop start: StoryStart;
  @State index: number = 0;
  private surfaceId: string = '';
  private controller: XComponentController = new XComponentController();
  private player: media.AVPlayer | null = null;

  aboutToAppear(): void {
    this.index = this.start.index;
  }

  aboutToDisappear(): void {
    this.player?.release();
    this.player = null;
  }

  current(): StoryItem {
    return this.start.stories[this.index];
  }

  async play(): Promise<void> {
    this.player?.release();
    const player = await media.createAVPlayer();
    this.player = player;
    player.on('stateChange', (state: string) => {
      if (state === 'initialized') {
        player.surfaceId = this.surfaceId;
        player.prepare();
      } else if (state === 'prepared') {
        player.play();
      } else if (state === 'completed') {
        this.next();
      }
    });
    player.on('error', () => this.next());
    const story = this.current();
    const headers = authHeaders();
    const source = media.createMediaSourceWithUrl(serverUrl(story.videoUrl), headers);
    await player.setMediaSource(source);
    markViewed(story);
  }

  next(): void {
    if (this.index + 1 >= this.start.stories.length) {
      this.nav.pop();
      return;
    }
    this.index += 1;
    this.play();
  }

  previous(): void {
    if (this.index > 0) {
      this.index -= 1;
      this.play();
    }
  }

  build() {
    NavDestination() {
      Stack({ alignContent: Alignment.TopStart }) {
        XComponent({ id: 'story', type: XComponentType.SURFACE, controller: this.controller })
          .onLoad(() => {
            this.surfaceId = this.controller.getXComponentSurfaceId();
            this.play();
          })
          .width('100%')
          .height('100%')
        Row() {
          Blank().layoutWeight(1).height('100%').onClick(() => this.previous())
          Blank().layoutWeight(2).height('100%').onClick(() => this.next())
        }
        .width('100%')
        .height('100%')
        if (this.current().title !== null) {
          Text(this.current().title).fontSize(CAPTION_SIZE).fontColor(Color.White).padding(PAGE_PADDING)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Color.Black)
    }
    .hideTitleBar(true)
  }
}
