import { ConfigurationConstant } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { api, ApiError, openStream, signOut } from '../../core/ApiClient';
import {
  AppNotification, Car, DiscountCardResult, EventPage, NotificationList, Overview, pinnedCar, VehicleFocus
} from '../../core/Models';
import { carTitle, formatDateTime } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, GAP, HEADING_SIZE, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';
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
const SIDEBAR_WIDTH = 280;
const ICON_SIZE = 22;
const MASCOT_SIZE = 72;
const PORTAL_SKELETON = [180, 120, 96, 96];
const TAB_SLIDE_MS = 260;
const TAB_SLIDE_SHIFT = 24;
const TAB_SLIDE = TransitionEffect.asymmetric(
  TransitionEffect.OPACITY.combine(TransitionEffect.translate({ x: TAB_SLIDE_SHIFT }))
    .animation({ duration: TAB_SLIDE_MS, curve: Curve.EaseOut }),
  TransitionEffect.IDENTITY
);

interface Section {
  id: string;
  label: string;
}

const SECTIONS: Section[] = [
  { id: 'home', label: 'Главная' },
  { id: 'garage', label: 'Гараж' },
  { id: 'orders', label: 'Заказы' },
  { id: 'visits', label: 'Визиты' },
  { id: 'sessions', label: 'Ремонт онлайн' }
];

const GUEST_TABS = ['home'];
const GUEST_LOCKED_FEATURES = [
  'Гараж и данные автомобилей', 'Заказы запчастей', 'Записи в сервис', 'Ремонт онлайн', 'История обслуживания',
  'Скидочная карта'
];
const LOCKED_HINT = 'Доступно после входа';

interface Shortcut {
  target: string;
  label: string;
}

const SHORTCUTS: Shortcut[] = [
  { target: 'Catalog', label: 'Каталог запчастей' },
  { target: 'Vin', label: 'Поиск по VIN' },
  { target: 'Order', label: 'Корзина' }
];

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
  @State showSidebar: boolean = false;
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
    this.showSidebar = false;
    this.nav.pushPath({ name: 'SignIn' });
  }

  selectTab(id: string): void {
    if (this.locked(id)) {
      this.signIn();
      return;
    }
    this.tab = id;
    this.showSidebar = false;
  }

  @Builder
  iconButton(symbol: Resource, label: string, action: () => void) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(symbol).fontSize(ICON_SIZE).fontColor([$r('app.color.copy')])
    }
    .width(CONTROL_HEIGHT)
    .height(CONTROL_HEIGHT)
    .backgroundColor(Color.Transparent)
    .accessibilityText(label)
    .onClick(action)
  }

  @Builder
  menuRow(label: string, locked: boolean, active: boolean, action: () => void) {
    Row({ space: 8 }) {
      Text(label).fontSize(BODY_SIZE).layoutWeight(1)
        .fontColor(active ? $r('app.color.accent_text') : locked ? $r('app.color.muted') : $r('app.color.copy'))
      if (locked) {
        SymbolGlyph($r('sys.symbol.lock')).fontSize(CAPTION_SIZE).fontColor([$r('app.color.muted')])
      }
    }
    .width('100%')
    .height(CONTROL_HEIGHT)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor(active ? $r('app.color.accent_wash') : Color.Transparent)
    .accessibilityText(locked ? `${label}. ${LOCKED_HINT}` : label)
    .enabled(!locked)
    .onClick(action)
  }

  @Builder
  guestHome() {
    Card() {
      Row({ space: GAP }) {
        Column({ space: 6 }) {
          Text('Добро пожаловать').fontSize(HEADING_SIZE).fontColor($r('app.color.copy'))
          Text('в Carmax.').fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_text'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Image($r('app.media.maxibot')).width(MASCOT_SIZE).height(MASCOT_SIZE).accessibilityText('Maxibot')
      }
      Text('Это ваш личный кабинет Carmax. Войдите по номеру телефона или email, чтобы увидеть свои данные.')
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.lock')).fontSize(CAPTION_SIZE).fontColor([$r('app.color.accent_text')])
        Text('Войдите, чтобы открыть').fontSize(CAPTION_SIZE).fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_text'))
      }
      ForEach(GUEST_LOCKED_FEATURES, (feature: string) => {
        Text(`• ${feature}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
      }, (feature: string) => feature)
      AppButton({ label: 'Войти или создать аккаунт', action: () => this.signIn() })
      AppButton({ label: 'Спросить Maxibot', secondary: true, action: () => this.nav.pushPath({ name: 'Maxibot' }) })
    }
  }

  @Builder
  sidebar() {
    Column({ space: 4 }) {
      Text('Разделы').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        .margin({ bottom: GAP })
      ForEach(SECTIONS, (section: Section) => {
        this.menuRow(section.label, this.locked(section.id), this.tab === section.id, () => this.selectTab(section.id))
      }, (section: Section) => section.id)
      Divider().margin({ top: GAP, bottom: GAP })
      ForEach(SHORTCUTS, (shortcut: Shortcut) => {
        this.menuRow(shortcut.label, this.guest, false, () => {
          this.showSidebar = false;
          this.nav.pushPath({ name: shortcut.target });
        })
      }, (shortcut: Shortcut) => shortcut.target)
      Divider().margin({ top: GAP, bottom: GAP })
      if (this.guest) {
        this.menuRow('Главная страница Carmax', false, false, () => {
          AppStorage.setOrCreate('home', 'Landing');
        })
      } else {
        this.menuRow('Настройки аккаунта', false, false, () => {
          this.showSidebar = false;
          this.showProfile = true;
        })
      }
      Blank()
      if (this.guest) {
        AppButton({ label: 'Войти или создать аккаунт', action: () => this.signIn() })
      } else {
        AppButton({ label: 'Выйти из аккаунта', secondary: true, action: () => signOut() })
      }
    }
    .padding(PAGE_PADDING)
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.panel'))
  }

  @Builder
  notificationSheet() {
    Column({ space: GAP }) {
      Row() {
        Text('Уведомления').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          .layoutWeight(1)
        if (this.unread > 0) {
          Button('Прочитать все', { type: ButtonType.Normal })
            .backgroundColor(Color.Transparent)
            .fontColor($r('app.color.accent_text'))
            .onClick(() => this.markAllRead())
        }
      }
      .width('100%')
      if (this.notifications.length === 0) {
        EmptyState({ title: 'Уведомлений нет', text: 'Здесь появятся новости о заказах и ремонте.' })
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
    Row() {
      this.iconButton($r('sys.symbol.line_3_horizontal'), 'Открыть боковое меню', () => this.showSidebar = true)
      Text('CARMAX').fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_text'))
        .layoutWeight(1)
      Button({ type: ButtonType.Circle }) {
        Image($r('app.media.maxibot')).width(ICON_SIZE + 6).height(ICON_SIZE + 6)
      }
      .width(CONTROL_HEIGHT)
      .height(CONTROL_HEIGHT)
      .backgroundColor(Color.Transparent)
      .accessibilityText('Открыть чат с Maxibot')
      .onClick(() => this.nav.pushPath({ name: 'Maxibot' }))
      if (!this.guest) {
        Badge({ count: this.unread, position: BadgePosition.RightTop, style: { badgeSize: 16 } }) {
          this.iconButton($r('sys.symbol.bell'), `Уведомления: ${this.unread}`, () => this.openNotifications())
        }
        .bindSheet($$this.showNotifications, this.notificationSheet(), { detents: [SheetSize.MEDIUM, SheetSize.LARGE] })
      }
      this.iconButton(this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK ?
        $r('sys.symbol.sun_max') : $r('sys.symbol.moon'), 'Сменить тему', () => this.toggleTheme())
    }
    .width('100%')
    .padding({ left: 8, right: 8 })
    .bindSheet($$this.showProfile, this.profileSheet(), { detents: [SheetSize.LARGE] })
  }

  @Builder
  profileSheet() {
    ProfileSheet({ linked: () => this.load() })
  }

  @Builder
  scopeStrip(pinnedHint: string, allHint: string) {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(carTitle(this.pinnedCar()?.make ?? null, this.pinnedCar()?.model ?? null, 'Все автомобили'))
          .fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
        Text(this.pinnedCar() === null ? allHint : pinnedHint).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.pinnedCar() !== null) {
        Button('Показать все', { type: ButtonType.Normal })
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
        EmptyState({ title: 'Не удалось загрузить кабинет', text: this.error, actionLabel: 'Повторить',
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
        selectTab: (id: string): void => this.selectTab(id), addVehicle: (): void => this.vehicleDialog.open(),
        focus: (carId: number | null): void => {
          this.focus(carId);
        }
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
      this.scopeStrip('Заказы для выбранного автомобиля', 'Сначала новые заказы по всему гаражу')
      OrdersTab({ orders: this.overview!.orders })
    } else if (this.tab === 'visits') {
      this.scopeStrip('Визиты для выбранного автомобиля', 'Сначала новые визиты по всему гаражу')
      VisitsTab({ visits: this.overview!.visits })
    } else {
      this.scopeStrip('Сеансы ремонта выбранного автомобиля', 'Текущие сеансы показаны первыми')
      SessionsTab({ sessions: this.overview!.sessions })
    }
  }

  build() {
    SideBarContainer(SideBarContainerType.Overlay) {
      this.sidebar()
      Column() {
        this.header()
        Scroll() {
          Column({ space: GAP }) {
            this.content()
          }
          .padding(PAGE_PADDING)
        }
        .layoutWeight(1)
        .align(Alignment.Top)
      }
      .backgroundColor($r('app.color.ground'))
    }
    .showSideBar($$this.showSidebar)
    .showControlButton(false)
    .sideBarWidth(SIDEBAR_WIDTH)
    .minSideBarWidth(SIDEBAR_WIDTH)
    .autoHide(false)
  }
}
