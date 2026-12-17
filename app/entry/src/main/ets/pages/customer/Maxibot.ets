import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { api, ApiError, postStream, STREAM_LOST, StreamResult } from '../../core/ApiClient';
import {
  Car, ChatEntry, ChatHistory, MaxibotAnswer, MaxibotPrompt, OfferArticle, OfferChoice, OfferChoices, OfferNavRef, Overview, PromptOption,
  PromptResult, ReferenceGarageCar, ReplyChoice, RowProductQuery, VehicleChoice, VehicleContext
} from '../../core/Models';
import { pluralRu } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING, PANEL_RADIUS } from '../../core/Theme';
import {
  Attachment, MAX_ATTACHMENTS, MaxibotAttachmentTray, MaxibotMediaViewer, MediaItem, mediaThumb, pickMedia, prepareAttachment,
  Uploaded, uploadAttachments
} from './MaxibotMedia';
import { CarOption, MaxibotCarChooser } from './MaxibotCarChooser';
import { faceForSeed, MaxibotFace } from './MaxibotFace';
import { MaxibotPerch } from './MaxibotPerch';
import { discardTake, MaxibotVoiceButton, playTake, VoiceTake } from './MaxibotVoice';

const WELCOME = t('Здравствуйте! Я Maxibot. Спросите меня о запчастях, совместимости, заказах или обслуживании.');
const GUEST_WELCOME = t('Здравствуйте! Я Maxibot. Спросите меня о запчастях, совместимости и ценах — это работает без входа в аккаунт. Заказы, гараж, записи в сервис и история обслуживания открываются после входа.');
const EMPTY_ANSWER = t('Не удалось подготовить ответ. Попробуйте ещё раз.');
const STALE_CHOICE = t('Этот выбор уже неактуален. Напишите, пожалуйста, запрос ещё раз.');
const CHOICE_FAILED = t('Не удалось сохранить выбор.');
const WAIT_FOR_ANSWER = t('Дождитесь завершения текущего запроса.');
const THINKING = t('Maxibot думает…');
const TURN_PATH = '/api/chat/user-question';
const HISTORY_PATH = '/api/chat/messages';
const PROMPT_PATH = '/api/maxi/prompt-response';
const CALLER_TIMEOUT_MS = 210000;
const POLL_MS = 3000;
const LIVE_TURN_TTL_MS = 300000;
const STEP_ROTATE_MS = 2500;
const MAX_AUTO_CONTINUE_HOPS = 1;
const SUBSTITUTION_REASON = 'part_substitution';
const GUEST_ID_MIN = 100000000;
const GUEST_ID_SPAN = 899999999;
const BUBBLE_WIDTH = '82%';
const SEND_ICON_SIZE = 20;
const INPUT_MAX_LINES = 4;
const MAX_MESSAGE_CHARS = 4000;
const BUBBLE_MEDIA_SIZE = 72;
const UPLOAD_FAILED = t('Не удалось загрузить вложения. Попробуйте ещё раз.');
const VIDEO_STILL_READING = t('Видео ещё обрабатывается, подождите секунду.');
const TOO_MANY_ATTACHMENTS = t('Можно прикрепить не больше {0} фото или видео за раз.', MAX_ATTACHMENTS);
const UNREADABLE_MEDIA = t('Не удалось прочитать файл. Подойдут фото и видео; попробуйте другой или сделайте фото.');
const PHOTO_CAPTION = t('Фотография нужной запчасти');
const VEHICLE_PROMPT_KIND = 'vehicle_id';
const FACE_SIZE = 28;
const VEHICLE_STALE = t('Этот выбор уже неактуален — ответьте, пожалуйста, на последний вопрос.');
const RESUME_SEARCH = 'Продолжить подбор';
const OVERVIEW_PATH = '/api/account/overview';
const VIN_LENGTH = 17;
const NO_VEHICLE = 'none';
const SESSION_VEHICLE = 'session';
const CAR_KEY = /^car:(\d+)$/;
const REFERENCE_KEY = /^reference:(\d+)$/;
const VIDEO_CAPTION = t('Видео нужной запчасти');

const STATUS_MESSAGES: Map<number, string> = new Map<number, string>([
  [408, t('Поиск занял слишком много времени. Попробуйте ещё раз.')],
  [429, t('Слишком много запросов подряд. Подождите минуту и повторите.')]
]);

const STAGE_STEPS: Map<string, string[]> = new Map<string, string[]>([
  ['understanding_request', [t('Разбираем запрос…'), t('Уточняем, что именно нужно найти…')]],
  ['checking_vehicle', [t('Определяем автомобиль…'), t('Сверяем данные машины…')]],
  ['catalog_search', [t('Открываем каталог модели…'), t('Загружаем узлы и группы каталога…'), t('Ищем нужный узел среди групп…'),
    t('Уточняем деталь внутри узла…')]],
  ['compatibility_check', [t('Проверяем применимость детали…'), t('Сверяем деталь с этим автомобилем…')]],
  ['vendor_lookup', [t('Проверяем наличие на складах…'), t('Собираем цены и сроки доставки…')]],
  ['analog_check', [t('Подбираем аналоги…'), t('Проверяем совместимость аналогов…'), t('Отсеиваем неподходящие…')]],
  ['offers_assembly', [t('Определяем страну производства…'), t('Группируем предложения…'), t('Готовим список вариантов…')]],
  ['image_processing', [t('Разбираем фотографию…'), t('Определяем деталь по снимку…')]],
  ['order_processing', [t('Проверяем данные заказа…'), t('Оформляем заказ…')]],
  ['reservation_processing', [t('Проверяем свободное время…'), t('Готовим запись…')]],
  ['preparing_response', [t('Готовим ответ…')]]
]);

interface Bubble {
  id: string;
  mine: boolean;
  text: string;
  prompt: MaxibotPrompt | null;
  offers: OfferChoices | null;
  offerNav: OfferNavRef | null;
  replies: ReplyChoice[];
  media: MediaItem[];
  vehicleLabel: string;
  vehicleKind: string;
  face: string;
  choice: string;
  picked: number;
}

export interface SessionVehicle {
  kind: string;
  label: string;
}

const ORDINAL_SIZE = 28;

function guestChatId(): string {
  let id = AppStorage.get<string>('guestChatId') ?? '';
  if (id === '') {
    id = `${Math.floor(GUEST_ID_MIN + Math.random() * GUEST_ID_SPAN)}`;
    AppStorage.setOrCreate('guestChatId', id);
  }
  return id;
}

function searchArgs(query: string): Record<string, Object> {
  const args: Record<string, Object> = { 'partName1': query, 'rawSearchQuery': query };
  return args;
}

@Component
export struct Maxibot {
  @Consume('nav') nav: NavPathStack;
  @Prop opening: string = '';
  @State bubbles: Bubble[] = [];
  @State draft: string = '';
  @State busy: boolean = false;
  @State stage: string = '';
  @State step: number = 0;
  @State error: string = '';
  @State attachments: Attachment[] = [];
  @State viewerItems: MediaItem[] = [];
  @State viewerIndex: number = 0;
  @State viewerOpen: boolean = false;
  @State garage: Overview | null = null;
  @State carChoice: string = '';
  @State sessionVehicle: SessionVehicle | null = null;
  @State activity: number = 0;
  @State voiceRecording: boolean = false;
  @State voiceProcessing: boolean = false;
  @State voiceReview: VoiceTake | null = null;
  private guest: boolean = (AppStorage.get<string>('token') ?? '') === '';
  private chatId: string = guestChatId();
  private scroller: Scroller = new Scroller();
  private pollTimer: number = -1;
  private stepTimer: number = -1;
  private gone: boolean = false;
  private sequence: number = 0;

  aboutToAppear(): void {
    this.bubbles = this.withFaces([this.bubble(false, this.guest ? GUEST_WELCOME : WELCOME, null)]);
    this.stepTimer = setInterval(() => {
      this.step++;
    }, STEP_ROTATE_MS);
    this.restore();
    this.loadGarage();
  }

  async loadGarage(): Promise<void> {
    if (this.guest) {
      return;
    }
    try {
      this.garage = await api<Overview>('GET', OVERVIEW_PATH);
    } catch (e) {
    }
  }

  vinCars(): Car[] {
    return (this.garage?.garage ?? []).filter((car: Car) => car.vin.trim().length === VIN_LENGTH);
  }

  referenceCars(): ReferenceGarageCar[] {
    return this.garage?.reference_garage ?? [];
  }

  listed(key: string): boolean {
    if (key === NO_VEHICLE) {
      return true;
    }
    if (key === SESSION_VEHICLE) {
      return this.sessionVehicle !== null;
    }
    if (key.startsWith('car:')) {
      return this.vinCars().some((car: Car) => `car:${car.id}` === key);
    }
    return this.referenceCars().some((entry: ReferenceGarageCar) => `reference:${entry.id}` === key);
  }

  selectionKey(): string {
    if (this.carChoice !== '') {
      return this.listed(this.carChoice) ? this.carChoice : NO_VEHICLE;
    }
    const cars = this.vinCars();
    const pinned = cars.find((car: Car) => car.id === this.garage?.pinned_car_id) ?? (cars.length > 0 ? cars[0] : undefined);
    return pinned === undefined ? NO_VEHICLE : `car:${pinned.id}`;
  }

  vehicleSelection(): Record<string, Object> {
    const key = this.selectionKey();
    const car = CAR_KEY.exec(key);
    if (car !== null) {
      const chosen: Record<string, Object> = { 'kind': 'car', 'carId': car[1] };
      return chosen;
    }
    const reference = REFERENCE_KEY.exec(key);
    if (reference !== null) {
      const chosen: Record<string, Object> = { 'kind': 'reference', 'referenceGarageId': reference[1] };
      return chosen;
    }
    const plain: Record<string, Object> = { 'kind': key === SESSION_VEHICLE ? SESSION_VEHICLE : NO_VEHICLE };
    return plain;
  }

  adoptVehicleContext(context: VehicleContext | undefined): void {
    if (context === undefined) {
      return;
    }
    if (context.key === SESSION_VEHICLE && (context.kind === 'temporary' || context.kind === 'reference')) {
      const label = (context.label ?? '').replace(/ · .*$/, '');
      this.sessionVehicle = { kind: context.kind, label: label === '' ? t('Автомобиль') : label };
      this.carChoice = SESSION_VEHICLE;
    } else if ((CAR_KEY.test(context.key) || REFERENCE_KEY.test(context.key)) && context.key !== this.selectionKey()) {
      this.carChoice = context.key;
      this.sessionVehicle = null;
      this.loadGarage();
    }
  }

  carOptions(): CarOption[] {
    const titled = (make: string, model: string): string => {
      const title = [make, model].filter((part: string) => (part ?? '') !== '').join(' ');
      return title === '' ? t('Автомобиль') : title;
    };
    const options: CarOption[] = this.vinCars().map((car: Car) => {
      const option: CarOption = {
        key: `car:${car.id}`, title: titled(car.make, car.model), year: car.year > 0 ? `${car.year}` : '',
        sub: car.vin.trim().toUpperCase(), vin: true, tone: ''
      };
      return option;
    });
    this.referenceCars().forEach((entry: ReferenceGarageCar) => {
      options.push({
        key: `reference:${entry.id}`, title: titled(entry.make, entry.model), year: entry.year !== null ? `${entry.year}` : '',
        sub: t('Справочный VIN · требуется уточнение'), vin: false, tone: 'reference'
      });
    });
    const session = this.sessionVehicle;
    if (session !== null) {
      options.push({
        key: SESSION_VEHICLE, title: session.label, year: '',
        sub: session.kind === 'reference' ? t('Справочный VIN · только для этого диалога') : t('Только для этого диалога'), vin: false,
        tone: session.kind === 'reference' ? 'reference' : 'session'
      });
    }
    return options;
  }

  pickVehicle(key: string): void {
    this.carChoice = key;
    if (key !== SESSION_VEHICLE) {
      this.sessionVehicle = null;
    }
  }

  chooseVehicle(choice: VehicleChoice): void {
    if (choice.kind === 'car' && choice.carId !== null) {
      this.carChoice = `car:${choice.carId}`;
    } else if (choice.kind === 'reference' && choice.referenceGarageId !== null) {
      this.carChoice = `reference:${choice.referenceGarageId}`;
    } else {
      this.carChoice = NO_VEHICLE;
    }
  }

  aboutToDisappear(): void {
    this.gone = true;
    clearTimeout(this.pollTimer);
    clearInterval(this.stepTimer);
    this.dropVoice();
  }

  bubble(mine: boolean, text: string, prompt: MaxibotPrompt | null = null, offers: OfferChoices | null = null,
    replies: ReplyChoice[] = [], offerNav: OfferNavRef | null = null, media: MediaItem[] = []): Bubble {
    this.sequence++;
    const made: Bubble = {
      id: `${Date.now()}-${this.sequence}`, mine: mine, text: text, prompt: prompt, offers: offers, offerNav: offerNav,
      replies: replies, media: media, vehicleLabel: '', vehicleKind: '', face: '', choice: '', picked: 0
    };
    return made;
  }

  withFaces(list: Bubble[]): Bubble[] {
    let previous = '';
    list.forEach((item: Bubble) => {
      if (item.mine) {
        return;
      }
      if (item.face === '') {
        item.face = faceForSeed(item.id, previous);
      }
      previous = item.face;
    });
    return list;
  }

  lastFace(): string {
    for (let i = this.bubbles.length - 1; i >= 0; i--) {
      if (!this.bubbles[i].mine) {
        return this.bubbles[i].face;
      }
    }
    return '';
  }

  append(made: Bubble): void {
    this.bubbles = this.withFaces(this.bubbles.concat([made]));
    setTimeout((): void => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 0);
  }

  push(mine: boolean, text: string, prompt: MaxibotPrompt | null = null, offers: OfferChoices | null = null,
    replies: ReplyChoice[] = [], offerNav: OfferNavRef | null = null, media: MediaItem[] = []): void {
    this.bubbles = this.withFaces(this.bubbles.concat([this.bubble(mine, text, prompt, offers, replies, offerNav, media)]));
    setTimeout((): void => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 0);
  }

  async history(): Promise<ChatHistory> {
    const body: Record<string, Object> = {};
    if (this.guest) {
      body['chatId'] = this.chatId;
    }
    return api<ChatHistory>('POST', HISTORY_PATH, body);
  }

  show(history: ChatHistory): void {
    const welcome = this.bubbles[0];
    this.bubbles = this.withFaces([welcome].concat((history.chat ?? []).map((entry: ChatEntry) =>
      this.bubble(entry.metadata.role === 'user', entry.text, null, entry.offerChoices ?? null, entry.replyChoices ?? [],
        entry.offerNav ?? null))));
    setTimeout((): void => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 0);
  }

  async restore(): Promise<void> {
    try {
      const history = await this.history();
      this.show(history);
      if (history.liveTurn !== undefined) {
        this.watch(history.liveTurn.stage);
      } else if (this.opening !== '') {
        this.draft = this.opening;
        this.send();
      }
    } catch (e) {
      this.error = (e as ApiError).message;
    }
  }

  watch(stage: string): void {
    this.busy = true;
    this.stage = stage;
    const started = Date.now();
    const tick = async (): Promise<void> => {
      if (this.gone) {
        return;
      }
      try {
        const history = await this.history();
        if (history.liveTurn !== undefined && Date.now() - started < LIVE_TURN_TTL_MS) {
          this.stage = history.liveTurn.stage;
        } else {
          this.show(history);
          this.busy = false;
          return;
        }
      } catch (e) {
      }
      this.pollTimer = setTimeout(tick, POLL_MS);
    };
    this.pollTimer = setTimeout(tick, POLL_MS);
  }

  async ask(texts: string[], args: Record<string, Object> | null, images: string[]): Promise<MaxibotAnswer> {
    const body: Record<string, Object> = {
      'userMessages': texts, 'userImages': images, 'source': 'chat', 'conversationChannel': 'web',
      'chatId': this.chatId, 'vehicleSelection': this.vehicleSelection(),
      'clientTurnId': util.generateRandomUUID(true)
    };
    if (args !== null) {
      body['functionArgs'] = args;
    }
    if (AppStorage.get<boolean>('mockApi')) {
      return api<MaxibotAnswer>('POST', TURN_PATH, body);
    }
    const result: StreamResult = await postStream(TURN_PATH, body, CALLER_TIMEOUT_MS, (stage: string) => {
      this.stage = stage;
    });
    if (result.status !== 200) {
      throw new ApiError(STATUS_MESSAGES.get(result.status) ?? t('Запрос к Maxibot завершился ошибкой ({0})', result.status),
        result.payload);
    }
    return result.payload as Object as MaxibotAnswer;
  }

  async converse(texts: string[], args: Record<string, Object> | null, images: string[] = []): Promise<void> {
    this.busy = true;
    this.error = '';
    let next = texts;
    let nextArgs = args;
    let nextImages = images;
    let hops = 0;
    try {
      while (!this.gone) {
        this.stage = '';
        const sentKey = this.selectionKey();
        const answer = await this.ask(next, nextArgs, nextImages);
        const switched = this.selectionKey() !== sentKey;
        if (!switched) {
          this.adoptVehicleContext(answer.vehicleContext);
        }
        const used = answer.vehicleContext !== undefined && answer.vehicleContext.kind !== 'none' &&
          answer.vehicleContext.kind !== 'pending' ? answer.vehicleContext : undefined;
        const text = (answer.response ?? '') === '' ? EMPTY_ANSWER : answer.response!;
        const usedLabel = used !== undefined ? ` (${used.label})` : '';
        const made = this.bubble(false, switched ? t('Ответ для прежнего автомобиля{0} — внизу уже выбран другой. ', usedLabel) +
          t('Повторите запрос, если он нужен для нового автомобиля.\n\n{0}', text) : text,
          answer.prompt ?? null, answer.offerChoices ?? null, answer.replyChoices ?? [], answer.offerNav ?? null);
        made.vehicleLabel = used?.label ?? '';
        made.vehicleKind = used?.kind ?? '';
        this.append(made);
        if (switched) {
          break;
        }
        const query = answer.autoContinue?.query ?? '';
        const limit = MAX_AUTO_CONTINUE_HOPS + (answer.autoContinue?.reason === SUBSTITUTION_REASON ? 1 : 0);
        if (query === '' || hops >= limit) {
          break;
        }
        hops++;
        next = [query];
        nextArgs = searchArgs(query);
        nextImages = [];
      }
    } catch (e) {
      const failure = e as ApiError;
      if (failure.message === STREAM_LOST) {
        this.watch(this.stage);
        return;
      }
      this.error = failure.message;
    }
    this.busy = false;
  }

  reading(): boolean {
    return this.attachments.some((entry: Attachment) => entry.preview === null);
  }

  async send(): Promise<void> {
    const text = this.draft.trim();
    const staged = this.attachments;
    if ((text === '' && staged.length === 0) || this.busy) {
      return;
    }
    if (this.reading()) {
      this.error = VIDEO_STILL_READING;
      return;
    }
    this.error = '';
    this.draft = '';
    this.busy = true;
    let uploaded: Uploaded;
    try {
      uploaded = await uploadAttachments(staged);
    } catch (e) {
      this.busy = false;
      this.error = UPLOAD_FAILED;
      this.draft = text;
      return;
    }
    this.attachments = [];
    const video = uploaded.media.some((item: MediaItem) => item.kind === 'video');
    this.push(true, text !== '' ? text : (video ? VIDEO_CAPTION : PHOTO_CAPTION), null, null, [], null, uploaded.media);
    this.converse(text === '' ? [] : [text], null, uploaded.urls);
  }

  async attach(): Promise<void> {
    const room = MAX_ATTACHMENTS - this.attachments.length;
    if (room <= 0) {
      this.error = TOO_MANY_ATTACHMENTS;
      return;
    }
    let uris: string[];
    try {
      uris = await pickMedia(room);
    } catch (e) {
      return;
    }
    if (uris.length === 0) {
      return;
    }
    this.error = '';
    const incoming = uris.map((uri: string) => {
      this.sequence++;
      const entry: Attachment = { id: `a${Date.now()}-${this.sequence}`, uri: uri, kind: '', preview: null, jpegs: [] };
      return entry;
    });
    this.attachments = this.attachments.concat(incoming);
    for (const entry of incoming) {
      const prepared = await prepareAttachment(entry.uri);
      if (this.gone) {
        return;
      }
      if (prepared === null) {
        this.attachments = this.attachments.filter((item: Attachment) => item.id !== entry.id);
        this.error = UNREADABLE_MEDIA;
        continue;
      }
      this.attachments = this.attachments.map((item: Attachment) => {
        if (item.id !== entry.id) {
          return item;
        }
        const ready: Attachment = {
          id: item.id, uri: item.uri, kind: prepared.kind, preview: prepared.preview, jpegs: prepared.jpegs
        };
        return ready;
      });
    }
  }

  heard(take: VoiceTake): void {
    if (this.voiceReview !== null) {
      discardTake(this.voiceReview.path);
    }
    this.voiceReview = take;
  }

  dropVoice(): void {
    if (this.voiceReview !== null) {
      discardTake(this.voiceReview.path);
    }
    this.voiceReview = null;
  }

  sendVoice(): void {
    const take = this.voiceReview;
    if (take === null || take.text.trim() === '' || this.busy) {
      return;
    }
    this.dropVoice();
    this.draft = take.text.trim();
    this.send();
  }

  @Builder
  voicePanel(take: VoiceTake) {
    Column({ space: 8 }) {
      Text(t('Проверьте расшифровку')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      TextArea({ text: take.text })
        .maxLines(INPUT_MAX_LINES)
        .borderRadius(CONTROL_RADIUS)
        .onChange((value: string) => {
          this.voiceReview = { text: value, path: take.path };
        })
      Row({ space: 8 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.play_fill')).fontSize(SEND_ICON_SIZE).fontColor([$r('app.color.accent_text')])
        }
        .width(CONTROL_HEIGHT)
        .height(CONTROL_HEIGHT)
        .backgroundColor($r('app.color.accent_wash'))
        .accessibilityText(t('Прослушать запись'))
        .onClick(() => playTake(take.path))
        Blank()
        Button(t('Отмена'), { type: ButtonType.Normal })
          .fontSize(CAPTION_SIZE)
          .height(CONTROL_HEIGHT)
          .backgroundColor(Color.Transparent)
          .fontColor($r('app.color.muted'))
          .onClick(() => this.dropVoice())
        Button(t('Перезаписать'), { type: ButtonType.Normal })
          .fontSize(CAPTION_SIZE)
          .height(CONTROL_HEIGHT)
          .backgroundColor(Color.Transparent)
          .fontColor($r('app.color.accent_text'))
          .onClick(() => this.dropVoice())
        Button(t('Отправить'), { type: ButtonType.Normal })
          .fontSize(CAPTION_SIZE)
          .height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS)
          .backgroundColor($r('app.color.accent'))
          .fontColor($r('app.color.on_accent'))
          .enabled(!this.busy && take.text.trim() !== '')
          .onClick(() => this.sendVoice())
      }
      .width('100%')
    }
    .width('100%')
    .padding(10)
    .borderRadius(CONTROL_RADIUS)
    .backgroundColor($r('app.color.panel'))
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 12 })))
  }

  view(items: MediaItem[], index: number): void {
    this.viewerItems = items;
    this.viewerIndex = index;
    this.viewerOpen = true;
  }

  openStaged(index: number): void {
    const uri = this.attachments[index].uri;
    const shown = this.attachments.filter((entry: Attachment) => entry.preview !== null).map((entry: Attachment) => {
      const item: MediaItem = { kind: entry.kind, uri: entry.uri, poster: entry.preview };
      return item;
    });
    this.view(shown, Math.max(0, shown.findIndex((item: MediaItem) => item.uri === uri)));
  }

  mark(id: string, choice: string, picked: number = 0): void {
    this.bubbles = this.bubbles.map((item: Bubble) => {
      if (item.id !== id) {
        return item;
      }
      const chosen: Bubble = {
        id: item.id, mine: item.mine, text: item.text, prompt: item.prompt, offers: item.offers, offerNav: item.offerNav,
        replies: item.replies, media: item.media, vehicleLabel: item.vehicleLabel, vehicleKind: item.vehicleKind, face: item.face,
        choice: choice, picked: picked
      };
      return chosen;
    });
  }

  live(item: Bubble): boolean {
    return !item.mine && !this.busy && item.choice === '' && item.picked === 0 &&
      this.bubbles[this.bubbles.length - 1].id === item.id;
  }

  answerWith(item: Bubble, label: string, reply: string, picked: number = 0): void {
    if (!this.live(item)) {
      promptAction.showToast({ message: WAIT_FOR_ANSWER });
      return;
    }
    this.mark(item.id, label, picked);
    this.push(true, reply);
    this.converse([reply], null);
  }

  menuItems(): NavigationMenuItem[] {
    const items: NavigationMenuItem[] = [];
    if (!this.guest) {
      items.push({ value: 'Telegram', action: () => this.nav.pushPath({ name: 'TelegramHistory' }) });
    }
    return items;
  }

  inspect(nav: OfferNavRef, entry: OfferChoice): void {
    const query: RowProductQuery = { navId: nav.id, level: nav.level, n: entry.index, guid: '', title: entry.title };
    this.nav.pushPath({ name: 'MaxibotProduct', param: query });
  }

  offerMeta(entry: OfferChoice): string {
    const facts: string[] = entry.articles.map((found: OfferArticle) =>
      found.kind === '' ? t('Артикул {0}', found.article) : t('Артикул {0} · {1}', found.article, found.kind));
    if (entry.variantCount > 0) {
      facts.push(`${entry.variantCount} ${pluralRu(entry.variantCount, t('вариант'), t('варианта'), t('вариантов'))}`);
    }
    const place = [entry.city, entry.timing].filter((part: string) => part !== '').join(' — ');
    if (place !== '') {
      facts.push(place);
    }
    return facts.join('\n');
  }

  async answerVehiclePrompt(item: Bubble, prompt: MaxibotPrompt, option: PromptOption): Promise<void> {
    this.busy = true;
    let result: PromptResult;
    try {
      result = await api<PromptResult>('POST', PROMPT_PATH, {
        'kind': prompt.kind, 'nonce': prompt.nonce, 'optionId': option.id, 'conversationChannel': 'web', 'chatId': this.chatId
      });
    } catch (e) {
      this.busy = false;
      promptAction.showToast({ message: CHOICE_FAILED });
      return;
    }
    this.busy = false;
    this.mark(item.id, option.label);
    if (result.status === 'stale') {
      this.push(false, VEHICLE_STALE, null);
      return;
    }
    if (result.status === 'switched' && result.selection !== undefined) {
      this.chooseVehicle(result.selection);
    }
    const text = (result.message ?? '') !== '' ? result.message! : (result.prompt?.text ?? '');
    if (text !== '' || result.prompt !== undefined) {
      this.push(false, text, result.prompt ?? null);
    }
    this.adoptVehicleContext(result.vehicleContext);
    if (result.status === 'resumed' && (result.vehicleSearchToken ?? '') !== '') {
      const args: Record<string, Object> = { 'vehicleSearchToken': result.vehicleSearchToken! };
      this.converse([RESUME_SEARCH], args);
    } else if (result.status === 'switched' && (result.queryText ?? '') !== '') {
      this.converse([result.queryText!], null);
    }
  }

  async choose(item: Bubble, option: PromptOption): Promise<void> {
    if (this.busy || item.prompt === null) {
      promptAction.showToast({ message: WAIT_FOR_ANSWER });
      return;
    }
    if (item.prompt.kind === VEHICLE_PROMPT_KIND) {
      await this.answerVehiclePrompt(item, item.prompt, option);
      return;
    }
    if (this.guest) {
      this.mark(item.id, option.label);
      this.push(true, option.label, null);
      this.converse([option.label], null);
      return;
    }
    this.busy = true;
    let result: PromptResult;
    try {
      result = await api<PromptResult>('POST', PROMPT_PATH, {
        'kind': item.prompt.kind, 'nonce': item.prompt.nonce, 'optionId': option.id, 'conversationChannel': 'web'
      });
    } catch (e) {
      this.busy = false;
      promptAction.showToast({ message: CHOICE_FAILED });
      return;
    }
    this.busy = false;
    this.mark(item.id, option.label);
    if (result.status === 'stale') {
      this.push(false, STALE_CHOICE, null);
      return;
    }
    if ((result.message ?? '') !== '') {
      this.push(false, result.message!, null);
    }
    const query = result.queryText ?? '';
    if (query === '') {
      return;
    }
    const args = searchArgs(query);
    if ((result.vin ?? '') !== '') {
      args['vin'] = result.vin!;
    }
    this.converse([query], args);
  }

  progressText(): string {
    const steps = STAGE_STEPS.get(this.stage) ?? [THINKING];
    return steps[this.step % steps.length];
  }

  @Builder
  textBubble(mine: boolean, text: string) {
    Text(text)
      .fontSize(BODY_SIZE)
      .fontColor(mine ? $r('app.color.on_accent') : $r('app.color.copy'))
      .copyOption(CopyOptions.LocalDevice)
      .padding({ left: 14, right: 14, top: 10, bottom: 10 })
      .borderRadius(PANEL_RADIUS)
      .backgroundColor(mine ? $r('app.color.accent') : $r('app.color.panel'))
  }

  @Builder
  offerRow(item: Bubble, entry: OfferChoice) {
    Row({ space: 10 }) {
      Text(item.picked === entry.index ? '✓' : `${entry.index}`)
        .fontSize(CAPTION_SIZE)
        .fontWeight(FontWeight.Bold)
        .textAlign(TextAlign.Center)
        .width(ORDINAL_SIZE)
        .height(ORDINAL_SIZE)
        .borderRadius(ORDINAL_SIZE / 2)
        .fontColor($r('app.color.accent_text'))
        .backgroundColor($r('app.color.accent_wash'))
      Column({ space: 4 }) {
        Text(entry.hasOriginal ? `${entry.title} · ${entry.kind === 'country' ? t('есть оригинал') : t('оригинал')}` : entry.title)
          .fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
        if (this.offerMeta(entry) !== '') {
          Text(this.offerMeta(entry)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (entry.price !== '') {
        Text(entry.price).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      }
      if (item.offerNav !== null) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.camera')).fontSize(CAPTION_SIZE + 4).fontColor([$r('app.color.accent_text')])
        }
        .width(CONTROL_HEIGHT)
        .height(CONTROL_HEIGHT)
        .backgroundColor(Color.Transparent)
        .accessibilityText(t('Фото и характеристики: {0}', entry.title))
        .onClick(() => this.inspect(item.offerNav!, entry))
      }
    }
    .width('100%')
    .padding(10)
    .borderRadius(CONTROL_RADIUS)
    .backgroundColor($r('app.color.panel'))
    .opacity(item.picked !== 0 && item.picked !== entry.index ? 0.45 : 1)
    .accessibilityText(`${entry.index}. ${entry.title}. ${entry.price}`)
    .onClick(() => this.answerWith(item, entry.kind === 'country' ? entry.title : `${entry.index}) ${entry.title}`, entry.reply, entry.index))
  }

  @Builder
  offerList(item: Bubble, offers: OfferChoices) {
    Column({ space: 8 }) {
      if (offers.before !== '') {
        this.textBubble(false, offers.before)
      }
      if (offers.header !== '') {
        Text(offers.header).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      ForEach(offers.entries, (entry: OfferChoice, position: number) => {
        if (entry.section !== '' && (position === 0 || offers.entries[position - 1].section !== entry.section)) {
          Text(entry.section).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
        }
        this.offerRow(item, entry)
      }, (entry: OfferChoice) => `${entry.index}`)
      if (offers.after !== '') {
        this.textBubble(false, offers.after)
      }
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  bubbleView(item: Bubble) {
    Column({ space: 8 }) {
      if (item.offers !== null) {
        this.offerList(item, item.offers)
      } else {
        this.textBubble(item.mine, item.text)
      }
      if (item.media.length > 0) {
        Row({ space: 6 }) {
          ForEach(item.media, (shown: MediaItem, index: number) => {
            Column() {
              mediaThumb(shown, BUBBLE_MEDIA_SIZE)
            }
            .accessibilityText(shown.kind === 'video' ? t('Открыть отправленное видео') : t('Открыть отправленное фото'))
            .onClick(() => this.view(item.media, index))
          }, (shown: MediaItem) => shown.uri)
        }
      }
      if (item.replies.length > 0 && this.live(item)) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(item.replies, (choice: ReplyChoice) => {
            Button(choice.label, { type: ButtonType.Normal })
              .fontSize(CAPTION_SIZE)
              .height(CONTROL_HEIGHT)
              .borderRadius(CONTROL_RADIUS)
              .margin({ right: 8, bottom: 8 })
              .backgroundColor($r('app.color.accent_wash'))
              .fontColor($r('app.color.accent_text'))
              .onClick(() => this.answerWith(item, choice.label, choice.reply))
          }, (choice: ReplyChoice) => choice.reply)
        }
      }
      if (item.prompt !== null && item.choice === '') {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(item.prompt.options, (option: PromptOption) => {
            Button(option.label, { type: ButtonType.Normal })
              .fontSize(CAPTION_SIZE)
              .height(CONTROL_HEIGHT)
              .borderRadius(CONTROL_RADIUS)
              .margin({ right: 8, bottom: 8 })
              .backgroundColor($r('app.color.accent_wash'))
              .fontColor($r('app.color.accent_text'))
              .enabled(!this.busy)
              .onClick(() => this.choose(item, option))
          }, (option: PromptOption) => option.id)
        }
      }
      if (item.choice !== '') {
        Text(t('Выбрано: {0}', item.choice)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      if (item.vehicleLabel !== '') {
        Text(`${item.vehicleKind === 'reference' ? t('Подбор по справочному VIN: ') : t('Автомобиль: ')}${item.vehicleLabel}`)
          .fontSize(CAPTION_SIZE)
          .fontColor(item.vehicleKind === 'reference' ? $r('app.color.warning_text') : $r('app.color.muted'))
      }
    }
    .alignItems(item.mine ? HorizontalAlign.End : HorizontalAlign.Start)
    .constraintSize({ maxWidth: BUBBLE_WIDTH })
  }

  @Builder
  viewer() {
    MaxibotMediaViewer({
      items: this.viewerItems,
      index: this.viewerIndex,
      onClose: () => {
        this.viewerOpen = false;
      }
    })
  }

  build() {
    NavDestination() {
      Column({ space: GAP }) {
        List({ space: GAP, scroller: this.scroller }) {
          ForEach(this.bubbles, (item: Bubble) => {
            ListItem() {
              Row({ space: 8 }) {
                if (!item.mine) {
                  MaxibotFace({ face: item.face, faceSize: FACE_SIZE })
                }
                this.bubbleView(item)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .justifyContent(item.mine ? FlexAlign.End : FlexAlign.Start)
            }
          }, (item: Bubble) => `${item.id}-${item.choice}-${item.picked}`)
        }
        .layoutWeight(1)
        .width('100%')
        if (this.busy) {
          Row({ space: 8 }) {
            MaxibotFace({ face: faceForSeed(`process-${this.sequence}`, this.lastFace()), faceSize: FACE_SIZE })
            LoadingProgress().width(24).height(24).color($r('app.color.accent_text'))
            Text(this.progressText()).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
          }
          .width('100%')
        }
        if (this.error !== '') {
          Text(this.error).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text')).width('100%')
        }
        Row({ space: 8 }) {
          if (this.carOptions().length > 0) {
            MaxibotCarChooser({
              cars: this.carOptions(),
              value: this.selectionKey(),
              onChange: (key: string) => this.pickVehicle(key)
            })
              .layoutWeight(1)
          } else {
            Blank()
          }
          MaxibotPerch({ busy: this.busy || this.voiceProcessing, activity: this.activity })
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
        if (this.voiceReview !== null) {
          this.voicePanel(this.voiceReview)
        }
        if (this.attachments.length > 0) {
          MaxibotAttachmentTray({
            files: $attachments,
            disabled: this.busy,
            onOpen: (index: number) => this.openStaged(index)
          })
        }
        Row({ space: 8 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.paperclip')).fontSize(SEND_ICON_SIZE).fontColor([$r('app.color.accent_text')])
          }
          .width(CONTROL_HEIGHT)
          .height(CONTROL_HEIGHT)
          .backgroundColor($r('app.color.accent_wash'))
          .accessibilityText(t('Прикрепить фото или видео'))
          .enabled(!this.busy && this.attachments.length < MAX_ATTACHMENTS)
          .visibility(this.voiceRecording ? Visibility.None : Visibility.Visible)
          .onClick(() => this.attach())
          if (!this.voiceRecording) {
            TextArea({ text: this.draft, placeholder: t('Напишите сообщение…') })
              .layoutWeight(1)
              .maxLength(MAX_MESSAGE_CHARS)
              .maxLines(INPUT_MAX_LINES)
              .borderRadius(CONTROL_RADIUS)
              .onChange((value: string) => {
                this.draft = value;
                this.activity++;
              })
          }
          if (this.draft.trim() !== '' || this.attachments.length > 0) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.paperplane')).fontSize(SEND_ICON_SIZE).fontColor([$r('app.color.on_accent')])
            }
            .width(CONTROL_HEIGHT)
            .height(CONTROL_HEIGHT)
            .backgroundColor($r('app.color.accent'))
            .accessibilityText(t('Отправить'))
            .enabled(!this.busy)
            .onClick(() => this.send())
          } else {
            MaxibotVoiceButton({
              disabled: this.busy,
              processing: $voiceProcessing,
              recording: $voiceRecording,
              onTake: (take: VoiceTake) => this.heard(take),
              onError: (message: string) => {
                this.error = message;
              }
            })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Bottom)
      }
      .padding(PAGE_PADDING)
      .height('100%')
      .backgroundColor($r('app.color.ground'))
      .onTouch((event: TouchEvent) => {
        if (event.type === TouchType.Down) {
          this.activity++;
        }
      })
      .bindContentCover(this.viewerOpen, this.viewer(), { modalTransition: ModalTransition.ALPHA })
    }
    .title('Maxibot')
    .menus(this.menuItems())
  }
}
