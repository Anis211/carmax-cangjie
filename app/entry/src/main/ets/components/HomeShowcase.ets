import { image } from '@kit.ImageKit';
import { api, fetchBytes } from '../core/ApiClient';
import { CAPTION_SIZE, GAP, PANEL_RADIUS } from '../core/Theme';

const STORY_SIZE = 64;
const STORY_RING = 3;
const BANNER_INTERVAL_MS = 5000;
const NAV_DESTINATIONS: Map<string, string> = new Map<string, string>([
  ['catalog', 'Catalog'], ['booking', 'Maxibot'], ['maxibot', 'Maxibot']
]);
const TAB_DESTINATIONS: Map<string, string> = new Map<string, string>([
  ['garage', 'garage'], ['orders', 'orders'], ['visits', 'visits'], ['discount_card', 'home']
]);

export interface BannerMedia {
  url: string;
  width: number;
  height: number;
}

export interface Banner {
  id: string;
  alt: string;
  destination: string;
  desktop: BannerMedia;
  mobile: BannerMedia | null;
}

export interface StoryItem {
  id: string;
  title: string | null;
  viewed: boolean;
  posterUrl: string;
  videoUrl: string;
}

export interface StoryStart {
  stories: StoryItem[];
  index: number;
}

interface BannerFeed {
  banners: Banner[];
}

interface StoryFeed {
  stories: StoryItem[];
}

export async function authedPixels(path: string): Promise<image.PixelMap> {
  return image.createImageSource(await fetchBytes(path)).createPixelMap();
}

@Component
export struct HomeShowcase {
  @Consume('nav') nav: NavPathStack;
  selectTab: (id: string) => void = (_: string) => {};
  @State banners: Banner[] = [];
  @State stories: StoryItem[] = [];
  @State pictures: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.banners = (await api<BannerFeed>('GET', '/api/account/banners')).banners;
      this.stories = (await api<StoryFeed>('GET', '/api/account/stories')).stories;
    } catch (e) {
      return;
    }
    const paths = this.banners.map((banner: Banner) => (banner.mobile ?? banner.desktop).url)
      .concat(this.stories.map((story: StoryItem) => story.posterUrl));
    for (const path of paths) {
      try {
        const pixels = await authedPixels(path);
        const next = new Map<string, image.PixelMap>(this.pictures);
        next.set(path, pixels);
        this.pictures = next;
      } catch (e) {
      }
    }
  }

  open(banner: Banner): void {
    const page = NAV_DESTINATIONS.get(banner.destination);
    if (page !== undefined) {
      this.nav.pushPath({ name: page });
      return;
    }
    this.selectTab(TAB_DESTINATIONS.get(banner.destination) ?? 'home');
  }

  build() {
    Column({ space: GAP }) {
      if (this.stories.length > 0) {
        Scroll() {
          Row({ space: GAP }) {
            ForEach(this.stories, (story: StoryItem, index: number) => {
              Column({ space: 4 }) {
                Stack() {
                  if (this.pictures.has(story.posterUrl)) {
                    Image(this.pictures.get(story.posterUrl)).width(STORY_SIZE).height(STORY_SIZE).borderRadius(STORY_SIZE / 2)
                      .objectFit(ImageFit.Cover)
                  }
                }
                .width(STORY_SIZE + STORY_RING * 2)
                .height(STORY_SIZE + STORY_RING * 2)
                .borderRadius(STORY_SIZE)
                .borderWidth(STORY_RING)
                .borderColor(story.viewed ? $r('app.color.muted') : $r('app.color.accent'))
                Text(story.title ?? '').fontSize(CAPTION_SIZE).fontColor($r('app.color.copy')).maxLines(1)
                  .width(STORY_SIZE + STORY_RING * 2).textAlign(TextAlign.Center)
              }
              .onClick(() => {
                const start: StoryStart = { stories: this.stories, index: index };
                this.nav.pushPath({ name: 'StoryPlayer', param: start });
              })
            }, (story: StoryItem) => `${story.id}:${story.viewed}`)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }
      if (this.banners.length > 0) {
        Swiper() {
          ForEach(this.banners, (banner: Banner) => {
            Stack() {
              if (this.pictures.has((banner.mobile ?? banner.desktop).url)) {
                Image(this.pictures.get((banner.mobile ?? banner.desktop).url)).width('100%').objectFit(ImageFit.Cover)
              }
            }
            .width('100%')
            .aspectRatio((banner.mobile ?? banner.desktop).width / (banner.mobile ?? banner.desktop).height)
            .borderRadius(PANEL_RADIUS)
            .clip(true)
            .accessibilityText(banner.alt)
            .onClick(() => this.open(banner))
          }, (banner: Banner) => banner.id)
        }
        .autoPlay(this.banners.length > 1)
        .interval(BANNER_INTERVAL_MS)
        .loop(true)
        .indicator(this.banners.length > 1)
        .width('100%')
      }
    }
    .width('100%')
  }
}
