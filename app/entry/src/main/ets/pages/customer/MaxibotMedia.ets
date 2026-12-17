import { t } from '../../core/I18n';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';
import { fileIo } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { api } from '../../core/ApiClient';
import { CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING } from '../../core/Theme';

export const MAX_ATTACHMENTS = 4;
const PHOTO_EDGE = 2048;
const PHOTO_QUALITY = 86;
const FRAME_EDGE = 1280;
const FRAME_QUALITY = 85;
const PREVIEW_EDGE = 240;
const VIDEO_FRAMES = 3;
const MICROSECONDS_PER_MS = 1000;
const THUMB_SIZE = 44;
const TILE_SIZE = 96;
const REMOVE_SIZE = 28;
const MAX_ZOOM = 4;
const DOUBLE_TAP_ZOOM = 2;
const DISMISS_DRAG = 120;
const STAGE_COLOR = '#0B0B0C';
const UPLOAD_PATH = '/api/images/bulk-upload';

const EXIF_ROTATION: Map<string, number> = new Map<string, number>([
  ['Right-top', 90], ['Left-top', 90], ['Bottom-right', 180], ['Bottom-left', 180], ['Left-bottom', 270],
  ['Right-bottom', 270]
]);

export interface Attachment {
  id: string;
  uri: string;
  kind: string;
  preview: image.PixelMap | null;
  jpegs: string[];
}

export interface MediaItem {
  kind: string;
  uri: string;
  poster: image.PixelMap | null;
}

interface Prepared {
  kind: string;
  preview: image.PixelMap;
  jpegs: string[];
}

interface UploadResult {
  urls?: string[];
}

export interface Uploaded {
  urls: string[];
  media: MediaItem[];
}

export async function pickMedia(room: number): Promise<string[]> {
  const options = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
  options.maxSelectNumber = room;
  const result = await new photoAccessHelper.PhotoViewPicker().select(options);
  return result.photoUris.slice(0, room);
}

function scaleFor(size: image.Size, edge: number): number {
  return Math.min(1, edge / Math.max(size.width, size.height, 1));
}

async function shrink(pixels: image.PixelMap, edge: number): Promise<void> {
  const scale = scaleFor(pixels.getImageInfoSync().size, edge);
  if (scale < 1) {
    await pixels.scale(scale, scale);
  }
}

async function jpeg(pixels: image.PixelMap, quality: number): Promise<string> {
  const packer = image.createImagePacker();
  try {
    const data = await packer.packToData(pixels, { format: 'image/jpeg', quality: quality });
    return new util.Base64Helper().encodeToStringSync(new Uint8Array(data));
  } finally {
    packer.release();
  }
}

async function preparePhoto(fd: number): Promise<Prepared | null> {
  const source = image.createImageSource(fd);
  try {
    const info = await source.getImageInfo().catch(() => null);
    if (info === null) {
      return null;
    }
    const orientation = await source.getImageProperty(image.PropertyKey.ORIENTATION).catch(() => '');
    const scale = scaleFor(info.size, PHOTO_EDGE);
    const pixels = await source.createPixelMap({
      desiredSize: { width: Math.max(1, Math.round(info.size.width * scale)),
        height: Math.max(1, Math.round(info.size.height * scale)) },
      rotate: EXIF_ROTATION.get(orientation) ?? 0
    });
    const encoded = await jpeg(pixels, PHOTO_QUALITY);
    await shrink(pixels, PREVIEW_EDGE);
    const made: Prepared = { kind: 'image', preview: pixels, jpegs: [encoded] };
    return made;
  } finally {
    source.release();
  }
}

export function frameTimes(durationMs: number, count: number): number[] {
  if (!(durationMs > 0) || count < 1) {
    return [0];
  }
  const times: number[] = [];
  for (let index = 0; index < count; index++) {
    times.push(Math.round(durationMs * MICROSECONDS_PER_MS * (index + 1) / (count + 1)));
  }
  return times;
}

async function prepareVideo(fd: number): Promise<Prepared | null> {
  const extractor = await media.createAVMetadataExtractor();
  let durationMs = 0;
  try {
    extractor.fdSrc = { fd: fd };
    const meta = await extractor.fetchMetadata();
    durationMs = Number(meta.duration ?? '0');
  } catch (e) {
    return null;
  } finally {
    await extractor.release();
  }
  const generator = await media.createAVImageGenerator();
  const frames: image.PixelMap[] = [];
  try {
    generator.fdSrc = { fd: fd };
    for (const time of frameTimes(durationMs, VIDEO_FRAMES)) {
      const frame = await generator.fetchFrameByTime(time, media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC,
        { width: -1, height: -1 }).catch(() => null);
      if (frame !== null) {
        await shrink(frame, FRAME_EDGE);
        frames.push(frame);
      }
    }
  } finally {
    await generator.release();
  }
  if (frames.length === 0) {
    return null;
  }
  const jpegs: string[] = [];
  for (const frame of frames) {
    jpegs.push(await jpeg(frame, FRAME_QUALITY));
  }
  const middle = Math.floor(frames.length / 2);
  frames.forEach((frame: image.PixelMap, index: number) => {
    if (index !== middle) {
      frame.release();
    }
  });
  await shrink(frames[middle], PREVIEW_EDGE);
  const made: Prepared = { kind: 'video', preview: frames[middle], jpegs: jpegs };
  return made;
}

async function withFile(uri: string, read: (fd: number) => Promise<Prepared | null>): Promise<Prepared | null> {
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    return await read(file.fd);
  } catch (e) {
    return null;
  } finally {
    fileIo.closeSync(file);
  }
}

export async function prepareAttachment(uri: string): Promise<Prepared | null> {
  return (await withFile(uri, preparePhoto)) ?? (await withFile(uri, prepareVideo));
}

export function pickFrames(frames: string[], count: number): string[] {
  if (count >= frames.length) {
    return frames;
  }
  if (count <= 1) {
    return [frames[Math.floor(frames.length / 2)]];
  }
  const picked: string[] = [];
  for (let i = 0; i < count; i++) {
    picked.push(frames[Math.round(i * (frames.length - 1) / (count - 1))]);
  }
  return picked;
}

export function planUpload(entries: Attachment[], slots: number): string[][] {
  const photos = entries.filter((entry: Attachment) => entry.kind !== 'video').length;
  const videos = entries.length - photos;
  const perVideo = videos > 0 ? Math.max(1, Math.floor((slots - photos) / videos)) : 0;
  return entries.map((entry: Attachment) => entry.kind === 'video' ? pickFrames(entry.jpegs, perVideo) : entry.jpegs);
}

export async function uploadAttachments(entries: Attachment[]): Promise<Uploaded> {
  const done: Uploaded = { urls: [], media: [] };
  if (entries.length === 0) {
    return done;
  }
  const plan = planUpload(entries, MAX_ATTACHMENTS);
  const images = plan.reduce((all: string[], files: string[]) => all.concat(files), [] as string[]);
  const result = await api<UploadResult>('POST', UPLOAD_PATH, { 'images': images });
  const urls = (result.urls ?? []).filter((url: string) => url !== '');
  if (urls.length !== images.length) {
    throw new Error(`uploaded ${urls.length} of ${images.length}`);
  }
  done.urls = urls;
  done.media = entries.map((entry: Attachment) => {
    const item: MediaItem = { kind: entry.kind, uri: entry.uri, poster: entry.preview };
    return item;
  });
  return done;
}

@Builder
export function mediaThumb(item: MediaItem, size: number) {
  Stack() {
    if (item.poster !== null) {
      Image(item.poster).width(size).height(size).objectFit(ImageFit.Cover).borderRadius(CONTROL_RADIUS)
    } else {
      Row().width(size).height(size).borderRadius(CONTROL_RADIUS).backgroundColor($r('app.color.accent_wash'))
    }
    if (item.kind === 'video') {
      SymbolGlyph($r('sys.symbol.play_fill')).fontSize(size / 3).fontColor([Color.White])
    }
  }
  .width(size)
  .height(size)
}

@Component
export struct MaxibotAttachmentTray {
  @Link files: Attachment[];
  @Prop disabled: boolean = false;
  onOpen: (index: number) => void = () => {};
  @State open: boolean = false;

  item(entry: Attachment): MediaItem {
    const made: MediaItem = { kind: entry.kind, uri: entry.uri, poster: entry.preview };
    return made;
  }

  @Builder
  pending(size: number) {
    Stack() {
      LoadingProgress().width(size / 2).height(size / 2).color($r('app.color.accent_text'))
    }
    .width(size)
    .height(size)
    .borderRadius(CONTROL_RADIUS)
    .backgroundColor($r('app.color.accent_wash'))
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        ForEach(this.files, (entry: Attachment) => {
          if (entry.preview === null) {
            this.pending(THUMB_SIZE)
          } else {
            mediaThumb(this.item(entry), THUMB_SIZE)
          }
        }, (entry: Attachment) => `${entry.id}-${entry.preview === null}`)
        Blank()
        Text(`${this.files.length}/${MAX_ATTACHMENTS}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .width('100%')
      .accessibilityText(t('Вложения: {0}. {1}', this.files.length, this.open ? t('Скрыть') : t('Посмотреть и удалить')))
      .onClick(() => {
        this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
          this.open = !this.open;
        });
      })
      if (this.open) {
        Column({ space: 8 }) {
          Row() {
            Text(t('Будут отправлены вместе с сообщением')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              .layoutWeight(1)
            Button(t('Готово'), { type: ButtonType.Normal })
              .fontSize(CAPTION_SIZE)
              .height(CONTROL_HEIGHT)
              .backgroundColor(Color.Transparent)
              .fontColor($r('app.color.accent_text'))
              .onClick(() => {
                this.open = false;
              })
          }
          .width('100%')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.files, (entry: Attachment, index: number) => {
              Stack({ alignContent: Alignment.TopEnd }) {
                if (entry.preview === null) {
                  this.pending(TILE_SIZE)
                } else {
                  mediaThumb(this.item(entry), TILE_SIZE)
                }
                Button({ type: ButtonType.Circle }) {
                  SymbolGlyph($r('sys.symbol.xmark')).fontSize(CAPTION_SIZE).fontColor([Color.White])
                }
                .width(REMOVE_SIZE)
                .height(REMOVE_SIZE)
                .margin(4)
                .backgroundColor('#99000000')
                .enabled(!this.disabled)
                .accessibilityText(t('Убрать вложение {0}', index + 1))
                .onClick(() => {
                  this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseIn }, () => {
                    this.files = this.files.filter((item: Attachment) => item.id !== entry.id);
                  });
                })
              }
              .margin({ right: 8, bottom: 8 })
              .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.82, y: 0.82 })))
              .accessibilityText(t('Открыть {0} {1}', entry.kind === 'video' ? t('видео') : t('фото'), index + 1))
              .onClick(() => {
                if (entry.preview !== null) {
                  this.onOpen(index);
                }
              })
            }, (entry: Attachment) => `${entry.id}-${entry.preview === null}`)
          }
        }
        .width('100%')
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 10 })))
      }
    }
    .width('100%')
    .padding(10)
    .borderRadius(CONTROL_RADIUS)
    .backgroundColor($r('app.color.panel'))
  }
}

@Component
export struct MaxibotMediaViewer {
  items: MediaItem[] = [];
  @State @Watch('reset') index: number = 0;
  onClose: () => void = () => {};
  @State zoom: number = 1;
  @State pinchBase: number = 1;
  @State panX: number = 0;
  @State panY: number = 0;
  @State panBaseX: number = 0;
  @State panBaseY: number = 0;
  @State drop: number = 0;
  @State chrome: boolean = true;

  reset(): void {
    this.zoom = 1;
    this.panX = 0;
    this.panY = 0;
    this.drop = 0;
  }

  zoomTo(value: number): void {
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
      this.zoom = Math.min(MAX_ZOOM, Math.max(1, value));
      if (this.zoom === 1) {
        this.panX = 0;
        this.panY = 0;
      }
    });
  }

  @Builder
  photo(item: MediaItem) {
    Image(item.uri)
      .width('100%')
      .height('100%')
      .objectFit(ImageFit.Contain)
      .scale({ x: this.zoom, y: this.zoom })
      .translate({ x: this.panX, y: this.panY })
      .gesture(GestureGroup(GestureMode.Exclusive,
        TapGesture({ count: 2 }).onAction(() => this.zoomTo(this.zoom > 1 ? 1 : DOUBLE_TAP_ZOOM)),
        TapGesture({ count: 1 }).onAction(() => {
          this.chrome = !this.chrome;
        }),
        PinchGesture()
          .onActionStart(() => {
            this.pinchBase = this.zoom;
          })
          .onActionUpdate((event: GestureEvent) => {
            this.zoom = Math.min(MAX_ZOOM, Math.max(1, this.pinchBase * event.scale));
          })
          .onActionEnd(() => this.zoomTo(this.zoom))
      ))
      .parallelGesture(PanGesture({ direction: PanDirection.All })
        .onActionStart(() => {
          this.panBaseX = this.panX;
          this.panBaseY = this.panY;
        })
        .onActionUpdate((event: GestureEvent) => {
          if (this.zoom > 1) {
            this.panX = this.panBaseX + event.offsetX;
            this.panY = this.panBaseY + event.offsetY;
          }
        }))
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Swiper() {
        ForEach(this.items, (item: MediaItem) => {
          Stack() {
            if (item.kind === 'video') {
              Video({ src: item.uri, previewUri: item.poster ?? undefined })
                .width('100%')
                .height('100%')
                .objectFit(ImageFit.Contain)
                .autoPlay(true)
                .controls(true)
            } else {
              this.photo(item)
            }
          }
          .width('100%')
          .height('100%')
        }, (item: MediaItem) => item.uri)
      }
      .index(this.index)
      .loop(this.items.length > 1)
      .indicator(this.items.length > 1)
      .disableSwipe(this.zoom > 1)
      .onChange((index: number) => {
        this.index = index;
      })
      .width('100%')
      .height('100%')
      .translate({ y: this.drop })
      .opacity(1 - Math.min(0.6, this.drop / (DISMISS_DRAG * 3)))
      .gesture(PanGesture({ direction: PanDirection.Down })
        .onActionUpdate((event: GestureEvent) => {
          if (this.zoom === 1) {
            this.drop = Math.max(0, event.offsetY);
          }
        })
        .onActionEnd(() => {
          if (this.drop > DISMISS_DRAG) {
            this.onClose();
          } else {
            this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, () => {
              this.drop = 0;
            });
          }
        }))
      if (this.chrome) {
        Row({ space: GAP }) {
          if (this.items.length > 1) {
            Text(`${this.index + 1} / ${this.items.length}`).fontSize(CAPTION_SIZE).fontColor(Color.White)
          }
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(20).fontColor([Color.White])
          }
          .width(CONTROL_HEIGHT)
          .height(CONTROL_HEIGHT)
          .backgroundColor('#33FFFFFF')
          .accessibilityText(t('Закрыть'))
          .onClick(() => this.onClose())
        }
        .padding(PAGE_PADDING)
        .transition(TransitionEffect.OPACITY)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(STAGE_COLOR)
  }
}
