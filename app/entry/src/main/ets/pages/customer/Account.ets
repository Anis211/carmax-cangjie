import { t } from '../../core/I18n';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { api, ApiError, openStream } from '../../core/ApiClient';
import {
  AppNotification, Car, DiscountCardResult, EventPage, NotificationList, Overview, pinnedCar, VehicleFocus
} from '../../core/Models';
import { carTitle, formatDateTime } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';
import { Skeleton } from '../../components/Skeleton';
import { AddVehicleDialog } from './AddVehicleDialog';
import { HomeTab } from './HomeTab';
import { GarageTab } from './GarageTab';
import { OrdersTab } from './OrdersTab';
import { VisitsTab } from './VisitsTab';
import { SessionsTab } from './SessionsTab';
import { ProfileSheet } from './ProfileSheet';

const RECONNECT_MS = 15000;
const STREAM_PATH = '/api/account/events/stream';
const ICON_SIZE = 22;
const MASCOT_SIZE = 72;
const LOGO_SIZE = 40;
const ACTION_SIZE = 46;
const ACTION_RADIUS = 14;
const SEARCH_HEIGHT = 52;
const SEARCH_RADIUS = 16;
const SEARCH_BUTTON_SIZE = 42;
const BAR_HEIGHT = 72;
const BAR_RADIUS = 36;
const BAR_INSET = 16;
const WELL_WIDTH = 62;
const WELL_HEIGHT = 50;
const LOCK_SIZE = 11;
const PORTAL_SKELETON = [180, 120, 96, 96];
const TAB_SLIDE_MS = 260;
const TAB_SLIDE_SHIFT = 24;
const TAB_SLIDE = TransitionEffect.asymmetric(
  TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: TAB_SLIDE_SHIFT }))
    .animation({ duration: TAB_SLIDE_MS, curve: Curve.EaseOut }),
  TransitionEffect.IDENTITY
);
const VIN_PATTERN = new RegExp('^[A-HJ-NPR-Z0-9]{17}$');
const MAX_QUERY_LENGTH = 64;

interface Destination {
  id: string;
  label: string;
  icon: Resource;
  activeIcon: Resource;
}

const DESTINATIONS: Destination[] = [
  { id: 'home', label: t('Главная'), icon: $r('sys.symbol.house'), activeIcon: $r('sys.symbol.house_fill') },
  { id: 'orders', label: t('Заказы'), icon: $r('sys.symbol.bag'), activeIcon: $r('sys.symbol.bag_fill') },
  { id: 'maxibot', label: 'Maxibot', icon: $r('sys.symbol.paperplane'), activeIcon: $r('sys.symbol.paperplane_fill') },
  {
    id: 'sessions', label: t('Ремонт онлайн'), icon: $r('sys.symbol.play_circle'),
    activeIcon: $r('sys.symbol.play_circle_fill')
  },
  { id: 'garage', label: t('Гараж'), icon: $r('sys.symbol.car'), activeIcon: $r('sys.symbol.car_fill') }
];

const GUEST_TABS = ['home', 'maxibot'];
const GUEST_LOCKED_FEATURES = [
  t('Гараж и данные автомобилей'), t('Заказы запчастей'), t('Записи в сервис'), t('Ремонт онлайн'), t('История обслуживания'),
  t('Скидочная карта')
];
const LOCKED_HINT = t('доступно после входа');

interface SearchQuery {
  kind: string;
  query: string;
  vin: string;
}

function classifySearch(raw: string): SearchQuery {
  const query = raw.replace(new RegExp('\\s+', 'g'), ' ').trim().slice(0, MAX_QUERY_LENGTH);
  if (query === '') {
    return { kind: 'empty', query: query, vin: '' };
  }
  const compact = query.replace(new RegExp('[\\s\\-.]', 'g'), '').toUpperCase();
  if (!VIN_PATTERN.test(compact)) {
    return { kind: 'article', query: query, vin: '' };
  }
  const plain = !new RegExp('[\\s\\-.]').test(query);
  const mixed = new RegExp('[A-Z]').test(compact) && new RegExp('\\d').test(compact);
  return { kind: mixed && plain ? 'vin' : 'ambiguous', query: query, vin: compact };
}

@Component
export struct Account {
  @Consume('nav') nav: NavPathStack;
  @Prop guest: boolean = false;
  @StorageProp('userName') userName: string = '';
  @StorageLink('colorMode') colorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  @State tab: string = 'home';
  @State overview: Overview | null = null;
  @State card: DiscountCardResult | null = null;
  @State error: string = '';
  @State unread: number = 0;
  @State notifications: AppNotification[] = [];
  @State query: string = '';
  @State choice: SearchQuery | null = null;
  @State showNotifications: boolean = false;
  @State showProfile: boolean = false;
  private lastEventId: number = 0;
  private wantedPin: number | null | undefined = undefined;
  private pinning: boolean = false;
  private timer: number = -1;
  private closeStream: () => void = () => {
  };
  private vehicleDialog: CustomDialogController = new CustomDialogController({
    builder: AddVehicleDialog({ added: () => this.load() }),
    autoCancel: true
  });

  aboutToAppear(): void {
    if (this.guest) {
      return;
    }
    this.load();
    this.catchUp();
    this.listen();
  }

  aboutToDisappear(): void {
    clearTimeout(this.timer);
    this.closeStream();
  }

  listen(): void {
    this.closeStream = openStream(STREAM_PATH, () => this.catchUp(), () => {
      this.timer = setTimeout(() => {
        this.catchUp();
        this.listen();
      }, RECONNECT_MS);
    });
  }

  async load(): Promise<void> {
    try {
      this.overview = await api<Overview>('GET', '/api/account/overview');
      this.card = await api<DiscountCardResult>('GET', '/api/account/discount-card');
      this.error = '';
    } catch (e) {
      this.error = (e as ApiError).message;
    }
  }

  pinnedCar(): Car | null {
    return this.overview === null ? null : pinnedCar(this.overview);
  }

  async focus(carId: number | null): Promise<void> {
    if (this.overview === null) {
      return;
    }
    this.overview.pinned_car_id = carId;
    this.wantedPin = carId;
    if (this.pinning) {
      return;
    }
    this.pinning = true;
    while (this.wantedPin !== undefined) {
      const wanted: number | null = this.wantedPin;
      const body: Record<string, Object> = {};
      if (wanted !== null) {
        body['car_id'] = wanted;
      }
      try {
        await api<VehicleFocus>('PATCH', '/api/account/vehicle-focus', body);
      } catch (e) {
        if (this.wantedPin === wanted) {
          promptAction.showToast({ message: (e as ApiError).message });
        }
      }
      if (this.wantedPin === wanted) {
        this.wantedPin = undefined;
      }
    }
    this.pinning = false;
    this.load();
  }

  async catchUp(): Promise<void> {
    try {
      const page = await api<EventPage>('GET', `/api/account/events?since=${this.lastEventId}`);
      this.unread = page.unread_notifications;
      if (page.events.length > 0 && page.last_id !== this.lastEventId) {
        const fresh = this.lastEventId > 0;
        this.lastEventId = page.last_id;
        if (fresh) {
          this.load();
        }
      }
    } catch (e) {
    }
  }

  async openNotifications(): Promise<void> {
    this.showNotifications = true;
    try {
      const list = await api<NotificationList>('GET', '/api/account/notifications');
      this.notifications = list.items;
      this.unread = list.unread_count;
    } catch (e) {
    }
  }

  async markAllRead(): Promise<void> {
    try {
      const result = await api<NotificationList>('POST', '/api/account/notifications', {});
      this.unread = result.unread_count;
      this.openNotifications();
    } catch (e) {
    }
  }

  toggleTheme(): void {
    const dark = this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.colorMode = dark ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
      ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    getContext(this).getApplicationContext().setColorMode(this.colorMode);
  }

  locked(id: string): boolean {
    return this.guest && !GUEST_TABS.includes(id);
  }

  signIn(): void {
    this.nav.pushPath({ name: 'SignIn' });
  }

  selectTab(id: string): void {
    if (this.locked(id)) {
      this.signIn();
      return;
    }
    if (id === 'maxibot') {
      this.nav.pushPath({ name: 'Maxibot' });
      return;
    }
    this.tab = id;
  }

  search(): void {
    const result = classifySearch(this.query);
    if (result.kind === 'empty') {
      return;
    }
    this.query = result.query;
    if (result.kind === 'vin') {
      this.searchVin(result.vin);
    } else if (result.kind === 'article') {
      this.searchArticle(result.query);
    } else {
      this.choice = result;
    }
  }

  searchVin(vin: string): void {
    this.choice = null;
    this.nav.pushPath({ name: 'Catalog', param: vin });
  }

  searchArticle(article: string): void {
    this.choice = null;
    this.nav.pushPath({ name: 'Maxibot', param: `Найдите деталь по артикулу ${article}` });
  }

  @Builder
  action(symbol: Resource, label: string, action: () => void, tint: ResourceColor = $r('app.color.copy')) {
    Button({ type: ButtonType.Normal }) {
      SymbolGlyph(symbol).fontSize(ICON_SIZE).fontColor([tint])
    }
    .width(ACTION_SIZE)
    .height(ACTION_SIZE)
    .backgroundColor($r('app.color.panel_soft'))
    .border({ width: 1, color: $r('app.color.line'), radius: ACTION_RADIUS })
    .accessibilityText(label)
    .onClick(action)
  }

  @Builder
  guestHome() {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 6 }) {
          Text(t('Добро пожаловать')).fontSize(HEADING_SIZE).fontColor($r('app.color.copy'))
          Text(t('в Carmax.')).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_text'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Image($r('app.media.maxibot')).width(MASCOT_SIZE).height(MASCOT_SIZE).accessibilityText('Maxibot')
      }
      Text(t('Это ваш личный кабинет Carmax. Войдите по номеру телефона или email, чтобы увидеть свои данные.'))
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.lock')).fontSize(CAPTION_SIZE).fontColor([$r('app.color.accent_text')])
        Text(t('Войдите, чтобы открыть')).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_text'))
      }
      ForEach(GUEST_LOCKED_FEATURES, (feature: string) => {
        Text(`• ${feature}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      }, (feature: string) => feature)
      AppButton({ label: t('Войти или создать аккаунт'), action: () => this.signIn() })
      AppButton({ label: t('Спросить Maxibot'), secondary: true, action: () => this.nav.pushPath({ name: 'Maxibot' }) })
    }
  }

  @Builder
  notificationSheet() {
    Column({ space: GAP }) {
      Row() {
        Text(t('Уведомления')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          .layoutWeight(1)
        if (this.unread > 0) {
          Button(t('Прочитать все'), { type: ButtonType.Normal })
            .backgroundColor(Color.Transparent)
            .fontColor($r('app.color.accent_text'))
            .onClick(() => this.markAllRead())
        }
      }
      .width('100%')
      if (this.notifications.length === 0) {
        EmptyState({ title: t('Уведомлений нет'), text: t('Здесь появятся новости о заказах и ремонте.') })
      }
      List({ space: GAP }) {
        ForEach(this.notifications, (item: AppNotification) => {
          ListItem() {
            Column({ space: 4 }) {
              Text(item.title).fontSize(BODY_SIZE).fontWeight(item.read_at === null ? FontWeight.Bold : FontWeight.Normal)
                .fontColor($r('app.color.copy'))
              Text(item.body).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
              Text(formatDateTime(item.created_at)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .onClick(() => {
              this.showNotifications = false;
              this.selectTab(item.tab === 'parts' ? 'orders' : item.tab === 'repairs' ? 'sessions' : 'home');
            })
          }
        }, (item: AppNotification) => `${item.id}`)
      }
      .layoutWeight(1)
    }
    .padding(PAGE_PADDING)
    .height('100%')
  }

  @Builder
  header() {
    Row({ space: 6 }) {
      Row({ space: 10 }) {
        Image($r('app.media.cm_logo')).width(LOGO_SIZE).height(LOGO_SIZE).borderRadius(LOGO_SIZE / 2)
        Text('CARMAX').fontSize(BODY_SIZE).fontWeight(FontWeight.Bolder).fontColor($r('app.color.copy'))
          .letterSpacing(1)
      }
      .layoutWeight(1)
      .accessibilityText(t('Перейти на главную страницу личного кабинета Carmax'))
      .onClick(() => this.selectTab('home'))
      if (!this.guest) {
        Badge({ count: this.unread, position: BadgePosition.RightTop, style: { badgeSize: 16 } }) {
          this.action($r('sys.symbol.bell'), t('Уведомления: {0}', this.unread), () => this.openNotifications())
        }
        .bindSheet($$this.showNotifications, this.notificationSheet(), { detents: [SheetSize.MEDIUM, SheetSize.LARGE] })
        this.action($r('sys.symbol.cart'), t('Корзина'), () => this.nav.pushPath({ name: 'Order' }))
      }
      this.action($r('sys.symbol.person'), this.guest ? t('Войти') : t('Мой профиль'), () => {
        if (this.guest) {
          this.signIn();
        } else {
          this.showProfile = true;
        }
      }, $r('app.color.accent_text'))
      this.action(this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ?
        $r('sys.symbol.sun_max') : $r('sys.symbol.moon'), t('Сменить тему'), () => this.toggleTheme())
    }
    .width('100%')
    .height(64)
    .padding({ left: 12, right: 12 })
    .bindSheet($$this.showProfile, this.profileSheet(), { detents: [SheetSize.LARGE] })
  }

  @Builder
  searchRow() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass')).fontSize(ICON_SIZE).fontColor([$r('app.color.muted')])
          .margin({ left: 14 })
        TextInput({ text: this.query, placeholder: t('Введите VIN автомобиля или артикул детали') })
          .layoutWeight(1)
          .height(SEARCH_HEIGHT - 8)
          .padding(0)
          .backgroundColor(Color.Transparent)
          .maxLength(MAX_QUERY_LENGTH)
          .enterKeyType(EnterKeyType.Search)
          .onChange((value: string) => {
            this.query = value;
            this.choice = null;
          })
          .onSubmit(() => this.search())
        Button({ type: ButtonType.Normal }) {
          SymbolGlyph($r('sys.symbol.arrow_right')).fontSize(ICON_SIZE).fontColor([$r('app.color.on_accent')])
        }
        .width(SEARCH_BUTTON_SIZE)
        .height(SEARCH_BUTTON_SIZE)
        .borderRadius(12)
        .margin({ right: 5 })
        .backgroundColor($r('app.color.accent'))
        .accessibilityText(t('Найти'))
        .onClick(() => this.search())
      }
      .width('100%')
      .height(SEARCH_HEIGHT)
      .backgroundColor($r('app.color.panel_soft'))
      .border({ width: 1, color: $r('app.color.line'), radius: SEARCH_RADIUS })
      if (this.choice !== null) {
        Row({ space: 8 }) {
          Text(t('VIN или артикул?')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).layoutWeight(1)
          Button('VIN', { type: ButtonType.Normal })
            .height(32).borderRadius(10).fontSize(CAPTION_SIZE)
            .backgroundColor($r('app.color.accent_wash')).fontColor($r('app.color.accent_text'))
            .onClick(() => this.searchVin(this.choice!.vin))
          Button(t('Артикул'), { type: ButtonType.Normal })
            .height(32).borderRadius(10).fontSize(CAPTION_SIZE)
            .backgroundColor($r('app.color.accent_wash')).fontColor($r('app.color.accent_text'))
            .onClick(() => this.searchArticle(this.choice!.query))
        }
        .width('100%')
      }
    }
    .padding({ left: 12, right: 12, bottom: 10 })
    .border({ width: { bottom: 1 }, color: $r('app.color.line') })
  }

  @Builder
  bottomBar() {
    Row() {
      ForEach(DESTINATIONS, (item: Destination) => {
        Stack({ alignContent: Alignment.BottomEnd }) {
          Column() {
            SymbolGlyph(this.tab === item.id ? item.activeIcon : item.icon).fontSize(ICON_SIZE + 2)
              .fontColor([this.tab === item.id ? $r('app.color.copy') : $r('app.color.copy_soft')])
          }
          .width(WELL_WIDTH)
          .height(WELL_HEIGHT)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.tab === item.id ? $r('app.color.panel_soft') : Color.Transparent)
          .border({ width: this.tab === item.id ? 1 : 0, color: $r('app.color.line'), radius: WELL_HEIGHT / 2 })
          if (this.locked(item.id)) {
            SymbolGlyph($r('sys.symbol.lock')).fontSize(LOCK_SIZE).fontColor([$r('app.color.muted')])
              .margin({ right: 10, bottom: 8 })
          }
        }
        .layoutWeight(1)
        .accessibilityText(this.locked(item.id) ? `${item.label}, ${LOCKED_HINT}` : item.label)
        .onClick(() => this.selectTab(item.id))
      }, (item: Destination) => item.id)
    }
    .height(BAR_HEIGHT)
    .padding({ left: 8, right: 8 })
    .margin({ left: BAR_INSET, right: BAR_INSET, bottom: BAR_INSET })
    .backgroundColor($r('app.color.panel'))
    .border({ width: 1, color: $r('app.color.line'), radius: BAR_RADIUS })
    .shadow({ radius: 18, color: $r('app.color.line'), offsetY: 6 })
  }

  @Builder
  profileSheet() {
    ProfileSheet({ linked: () => this.load() })
  }

  @Builder
  scopeStrip(pinnedHint: string, allHint: string) {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(carTitle(this.pinnedCar()?.make ?? null, this.pinnedCar()?.model ?? null, t('Все автомобили')))
          .fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
        Text(this.pinnedCar() === null ? allHint : pinnedHint).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.pinnedCar() !== null) {
        Button(t('Показать все'), { type: ButtonType.Normal })
          .backgroundColor(Color.Transparent)
          .fontColor($r('app.color.accent_text'))
          .onClick(() => this.focus(null))
      }
    }
    .width('100%')
  }

  @Builder
  content() {
    if (this.guest) {
      this.guestHome()
    } else if (this.overview === null) {
      if (this.error === '') {
        Skeleton({ blocks: PORTAL_SKELETON })
      } else {
        EmptyState({ title: t('Не удалось загрузить кабинет'), text: this.error, actionLabel: t('Повторить'),
          action: () => this.load() })
      }
    } else {
      ForEach([this.tab], (tab: string) => {
        Column({ space: GAP }) {
          this.tabBody()
        }
        .transition(TAB_SLIDE)
      }, (tab: string) => tab)
    }
  }

  @Builder
  tabBody() {
    if (this.tab === 'home') {
      HomeTab({
        overview: this.overview!, card: this.card, name: this.userName,
        selectTab: (id: string): void => this.selectTab(id)
      })
    } else if (this.tab === 'garage') {
      GarageTab({
        overview: this.overview!, changed: (): void => {
          this.load();
        }, addVehicle: (): void => this.vehicleDialog.open(),
        focus: (carId: number | null): void => {
          this.focus(carId);
        }
      })
    } else if (this.tab === 'orders') {
      this.scopeStrip(t('Заказы для выбранного автомобиля'), t('Сначала новые заказы по всему гаражу'))
      OrdersTab({ orders: this.overview!.orders })
    } else if (this.tab === 'visits') {
      this.scopeStrip(t('Визиты для выбранного автомобиля'), t('Сначала новые визиты по всему гаражу'))
      VisitsTab({ visits: this.overview!.visits })
    } else {
      this.scopeStrip(t('Сеансы ремонта выбранного автомобиля'), t('Текущие сеансы показаны первыми'))
      SessionsTab({ sessions: this.overview!.sessions })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.header()
        this.searchRow()
        Scroll() {
          Column({ space: GAP }) {
            this.content()
          }
          .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: PAGE_PADDING,
            bottom: BAR_HEIGHT + BAR_INSET * 2 })
        }
        .layoutWeight(1)
        .align(Alignment.Top)
      }
      .height('100%')
      this.bottomBar()
    }
    .height('100%')
    .backgroundColor($r('app.color.ground'))
  }
}
