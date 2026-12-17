import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { api } from '../../core/ApiClient';
import { errorText, putBytes, submissionKey, withQuery } from '../../core/AdminApi';
import { AdminBanner, AdminStory, BannerDestination, BannerList, BannerUploadResult, StoryList,
  StoryResult } from '../../core/AdminModels';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { caption, ChipOption, ChipRow, errorLine, sectionTitle } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { toneText } from '../../components/StatusPill';
import { authedPixels } from '../../components/HomeShowcase';

const POSTER_QUALITY = 90;
const STORY_STATUS: Map<string, string> = new Map<string, string>([
  ['draft', t('Черновик')], ['processing', t('Готовится к показу')], ['ready', t('Готово')], ['published', t('Опубликовано')],
  ['failed', t('Ошибка')]
]);
const TABS: ChipOption[] = [{ id: 'stories', label: t('Истории') }, { id: 'banners', label: t('Баннеры главной') }];

interface KeyBody {
  submissionKey: string;
}

interface TitleBody {
  submissionKey: string;
  title: string;
}

interface ActionBody {
  submissionKey: string;
  action: string;
}

interface MediaRef {
  key: string;
}

interface BannerBody {
  submissionKey: string;
  title: string;
  altText: string;
  destination: string;
  desktop: MediaRef;
  status: string;
}

async function pickFile(mime: photoAccessHelper.PhotoViewMIMETypes): Promise<string> {
  const options = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = mime;
  options.maxSelectNumber = 1;
  const result = await new photoAccessHelper.PhotoViewPicker().select(options);
  return result.photoUris.length === 0 ? '' : result.photoUris[0];
}

function readAll(uri: string): ArrayBuffer {
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const size = fileIo.statSync(file.fd).size;
    const buffer = new ArrayBuffer(size);
    fileIo.readSync(file.fd, buffer);
    return buffer;
  } finally {
    fileIo.closeSync(file);
  }
}

async function jpegOf(uri: string): Promise<ArrayBuffer> {
  const file = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const pixels = await image.createImageSource(file.fd).createPixelMap();
    return await image.createImagePacker().packing(pixels, { format: 'image/jpeg', quality: POSTER_QUALITY });
  } finally {
    fileIo.closeSync(file);
  }
}

@Component
export struct AdminMedia {
  @State tab: string = 'stories';
  @State stories: AdminStory[] = [];
  @State transcoder: boolean = true;
  @State banners: AdminBanner[] = [];
  @State destinations: BannerDestination[] = [];
  @State pictures: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  @State error: string = '';
  @State busy: boolean = false;
  @State creating: boolean = false;
  @State title: string = '';
  @State altText: string = '';
  @State destination: string = 'catalog';
  @State uploadedKey: string = '';

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      const stories = await api<StoryList>('GET', '/api/admin/workspace/stories');
      this.stories = stories.stories;
      this.transcoder = stories.transcoder;
      const banners = await api<BannerList>('GET', '/api/admin/workspace/banners');
      this.banners = banners.banners;
      this.destinations = banners.destinations;
      this.error = '';
      this.loadPictures();
    } catch (e) {
      this.error = errorText(e);
    }
  }

  async loadPictures(): Promise<void> {
    const paths = this.stories.filter((story: AdminStory) => story.posterUrl !== null)
      .map((story: AdminStory) => story.posterUrl as string)
      .concat(this.banners.map((banner: AdminBanner) => banner.desktop.url));
    for (const path of paths) {
      if (this.pictures.has(path)) {
        continue;
      }
      try {
        const next = new Map<string, image.PixelMap>(this.pictures);
        next.set(path, await authedPixels(path));
        this.pictures = next;
      } catch (e) {
      }
    }
  }

  async step(work: () => Promise<Object>, done: string): Promise<void> {
    this.busy = true;
    try {
      await work();
      promptAction.showToast({ message: done });
      await this.load();
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  newStory(): void {
    const body: TitleBody = { submissionKey: submissionKey(), title: '' };
    this.step(() => api<Object>('POST', '/api/admin/workspace/stories', body as Object as Record<string, Object>),
      t('История создана — загрузите видео'));
  }

  uploadVideo(story: AdminStory): void {
    this.step(async () => {
      const uri = await pickFile(photoAccessHelper.PhotoViewMIMETypes.VIDEO_TYPE);
      if (uri === '') {
        return new Object();
      }
      return putBytes<StoryResult>(withQuery(`/api/admin/workspace/stories/${story.id}/video`,
        [['submissionKey', submissionKey()], ['name', uri.split('/').pop() ?? '']]), readAll(uri), 'video/mp4');
    }, t('Видео загружено'));
  }

  uploadPoster(story: AdminStory): void {
    this.step(async () => {
      const uri = await pickFile(photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE);
      if (uri === '') {
        return new Object();
      }
      return putBytes<StoryResult>(withQuery(`/api/admin/workspace/stories/${story.id}/poster`,
        [['submissionKey', submissionKey()]]), await jpegOf(uri), 'image/jpeg');
    }, t('Обложка сохранена'));
  }

  storyAction(story: AdminStory, action: string): void {
    const body: ActionBody = { submissionKey: submissionKey(), action: action };
    this.step(() => api<Object>('PATCH', `/api/admin/workspace/stories/${story.id}`, body as Object as Record<string, Object>),
      action === 'publish' ? t('История опубликована') : t('История снята с публикации'));
  }

  deleteStory(story: AdminStory): void {
    const body: KeyBody = { submissionKey: submissionKey() };
    this.step(() => api<Object>('DELETE', `/api/admin/workspace/stories/${story.id}`, body as Object as Record<string, Object>),
      t('История удалена'));
  }

  bannerAction(banner: AdminBanner, action: string): void {
    const body: ActionBody = { submissionKey: submissionKey(), action: action };
    this.step(() => api<Object>('PATCH', `/api/admin/workspace/banners/${banner.id}`, body as Object as Record<string, Object>),
      action === 'publish' ? t('Баннер опубликован') : t('Баннер снят с главной'));
  }

  deleteBanner(banner: AdminBanner): void {
    const body: KeyBody = { submissionKey: submissionKey() };
    this.step(() => api<Object>('DELETE', `/api/admin/workspace/banners/${banner.id}`, body as Object as Record<string, Object>),
      t('Баннер удалён'));
  }

  async uploadBannerImage(): Promise<void> {
    this.busy = true;
    try {
      const uri = await pickFile(photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE);
      if (uri !== '') {
        const result = await putBytes<BannerUploadResult>(withQuery('/api/admin/workspace/banners/upload', [['kind', 'desktop']]),
          readAll(uri), 'application/octet-stream');
        this.uploadedKey = result.upload.key;
        this.error = result.upload.warnings.join(' ');
      }
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.busy = false;
    }
  }

  createBanner(): void {
    const body: BannerBody = { submissionKey: submissionKey(), title: this.title, altText: this.altText,
      destination: this.destination, desktop: { key: this.uploadedKey }, status: 'draft' };
    this.step(() => api<Object>('POST', '/api/admin/workspace/banners', body as Object as Record<string, Object>),
      t('Баннер сохранён как черновик')).then(() => {
      this.creating = false;
      this.uploadedKey = '';
    });
  }

  destinationChips(): ChipOption[] {
    return this.destinations.map((item: BannerDestination) => {
      const option: ChipOption = { id: item.key, label: item.label };
      return option;
    });
  }

  @Builder
  bannerForm() {
    Scroll() {
      Column({ space: GAP }) {
        Text(t('Новый баннер')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        caption(t('Изображение для компьютера: от 1200×400 px, соотношение 2:1 – 3.2:1 (рекомендуем 2000×800).'))
        AppButton({ label: this.uploadedKey === '' ? t('Выбрать изображение') : t('Изображение загружено'), secondary: true,
          loading: this.busy, action: () => this.uploadBannerImage() })
        TextInput({ text: this.title, placeholder: t('Внутреннее название') }).height(CONTROL_HEIGHT).borderRadius(CONTROL_RADIUS)
          .maxLength(80).onChange((value: string) => {
            this.title = value;
          })
        TextInput({ text: this.altText, placeholder: t('Описание изображения') }).height(CONTROL_HEIGHT).borderRadius(CONTROL_RADIUS)
          .maxLength(300).onChange((value: string) => {
            this.altText = value;
          })
        caption(t('Куда ведёт баннер'))
        ChipRow({ options: this.destinationChips(), selected: this.destination, onSelect: (id: string) => {
          this.destination = id;
        } })
        errorLine(this.error)
        AppButton({ label: t('Сохранить'), ready: this.uploadedKey !== '' && this.title !== '' && this.altText !== '',
          action: () => this.createBanner() })
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
    }
  }

  @Builder
  storyCard(story: AdminStory) {
    Card() {
      Row({ space: GAP }) {
        if (story.posterUrl !== null && this.pictures.has(story.posterUrl)) {
          Image(this.pictures.get(story.posterUrl)).width(56).height(56).borderRadius(28).objectFit(ImageFit.Cover)
        }
        Column({ space: 2 }) {
          Text(story.title ?? t('Без заголовка')).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
          Text(STORY_STATUS.get(story.status) ?? story.status).fontSize(CAPTION_SIZE)
            .fontColor(toneText(story.status === 'published' ? 'success' : story.status === 'failed' ? 'danger' : 'info'))
          if (story.durationMs !== null) {
            caption(t('{0} с', Math.round(story.durationMs / 1000)))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      if (story.error !== null) {
        Text(story.error).fontSize(CAPTION_SIZE).fontColor(toneText('danger'))
      }
      if (story.publishRequested) {
        caption(t('Опубликуется автоматически, когда видео будет готово'))
      }
      Row({ space: GAP }) {
        if (story.status !== 'published') {
          Text(story.hasVideo ? t('Заменить видео') : t('Загрузить видео')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
            .onClick(() => this.uploadVideo(story))
        }
        if (story.hasVideo) {
          Text(t('Обложка')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.uploadPoster(story))
        }
        Text(story.status === 'published' ? t('Снять') : t('Опубликовать')).fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.accent_text'))
          .onClick(() => this.storyAction(story, story.status === 'published' ? 'unpublish' : 'publish'))
        Text(t('Удалить')).fontSize(CAPTION_SIZE).fontColor(toneText('danger')).onClick(() => this.deleteStory(story))
      }
    }
  }

  @Builder
  bannerCard(banner: AdminBanner) {
    Card() {
      if (this.pictures.has(banner.desktop.url)) {
        Image(this.pictures.get(banner.desktop.url)).width('100%').aspectRatio(banner.desktop.width / banner.desktop.height)
          .borderRadius(8).objectFit(ImageFit.Cover)
      }
      Text(banner.title).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
      caption(`${banner.destinationLabel ?? banner.destination} · ${banner.status === 'published' ?
        t('на главной, позиция {0}', banner.position ?? '') : t('черновик')}`)
      Row({ space: GAP }) {
        Text(banner.status === 'published' ? t('Снять с главной') : t('Опубликовать')).fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.accent_text'))
          .onClick(() => this.bannerAction(banner, banner.status === 'published' ? 'unpublish' : 'publish'))
        Text(t('Удалить')).fontSize(CAPTION_SIZE).fontColor(toneText('danger')).onClick(() => this.deleteBanner(banner))
      }
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          ChipRow({ options: TABS, selected: this.tab, onSelect: (id: string) => {
            this.tab = id;
          } })
          errorLine(this.error)
          if (this.tab === 'stories') {
            if (!this.transcoder) {
              caption(t('На сервере нет ffmpeg: загружайте MP4 с H.264/AAC.'))
            }
            AppButton({ label: t('Новая история'), loading: this.busy, action: () => this.newStory() })
            ForEach(this.stories, (story: AdminStory) => {
              this.storyCard(story)
            }, (story: AdminStory) => `${story.id}:${story.status}:${story.posterUrl ?? ''}`)
          } else {
            AppButton({ label: t('Новый баннер'), action: () => {
              this.creating = true;
            } })
            sectionTitle(t('Порядок на главной'))
            ForEach(this.banners, (banner: AdminBanner) => {
              this.bannerCard(banner)
            }, (banner: AdminBanner) => `${banner.id}:${banner.status}`)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
      .bindSheet($$this.creating, this.bannerForm(), { detents: [SheetSize.LARGE] })
    }
    .title(t('Медиа'))
    .backgroundColor($r('app.color.ground'))
  }
}
