import { signOut } from '../../core/ApiClient';
import { AppButton } from '../../components/AppButton';
import { BODY_SIZE, CAPTION_SIZE, GAP, KICKER_SIZE, PAGE_PADDING, PANEL_RADIUS, TITLE_SIZE } from '../../core/Theme';

interface MenuItem {
  page: string;
  title: string;
  hint: string;
  icon: Resource;
}

interface MenuGroup {
  title: string;
  items: MenuItem[];
}

const MENU: MenuGroup[] = [
  { title: '', items: [{ page: 'AdminDashboard', title: 'Главная', hint: 'Что требует внимания сейчас', icon: $r('sys.symbol.house') }] },
  { title: 'Операции', items: [
    { page: 'AdminDay', title: 'Общая', hint: 'Все заказы и ремонты выбранного дня', icon: $r('sys.symbol.calendar') },
    { page: 'Repair', title: 'Командный центр', hint: 'Визиты, прибытие, ассистент', icon: $r('sys.symbol.car_side_and_tool_lineweight_4') },
    { page: 'AdminOrders', title: 'Заказы', hint: 'Закупки, поставки и выдача', icon: $r('sys.symbol.cart') },
    { page: 'PartsRequests', title: 'Подбор запчастей', hint: 'Заявки мастеров', icon: $r('sys.symbol.magnifyingglass') },
    { page: 'AdminRepairs', title: 'Работы в процессе', hint: 'Доска ремонта и боксы', icon: $r('sys.symbol.car_side_and_tool_lineweight_4') },
    { page: 'AdminBalances', title: 'Баланс', hint: 'Долги клиентов и оплаты', icon: $r('sys.symbol.wallet') },
    { page: 'AdminMedia', title: 'Медиа', hint: 'Истории и баннеры главной', icon: $r('sys.symbol.film') }
  ] },
  { title: 'Магазин', items: [
    { page: 'Catalog', title: 'Подбор по категориям', hint: 'Каталог по VIN', icon: $r('sys.symbol.list_bullet') },
    { page: 'AdminReference', title: 'База VIN', hint: 'Справочник автомобилей', icon: $r('sys.symbol.doc_text') },
    { page: 'AdminStock', title: 'Складские остатки', hint: 'Наш склад', icon: $r('sys.symbol.storagebox') },
    { page: 'AdminSupplierStock', title: 'Наличие у поставщиков', hint: 'Поиск по артикулу', icon: $r('sys.symbol.magnifyingglass') },
    { page: 'AdminVinHistory', title: 'История поиска', hint: 'Сохранённые подборы по VIN', icon: $r('sys.symbol.clock') }
  ] },
  { title: 'Клиенты и команда', items: [
    { page: 'AdminCrm', title: 'Клиенты CRM', hint: 'Карточки клиентов и автомобили', icon: $r('sys.symbol.person_2') },
    { page: 'AdminAddCustomer', title: 'Добавить клиента', hint: 'Новая карточка вручную', icon: $r('sys.symbol.person_badge_plus') },
    { page: 'AdminWorkers', title: 'Мастера', hint: 'Журнал работ и выплаты', icon: $r('sys.symbol.person') }
  ] },
  { title: 'Система', items: [
    { page: 'AdminShopSettings', title: 'Настройки магазина', hint: 'Уведомления о заказах и контакты', icon: $r('sys.symbol.bell') },
    { page: 'ServerSettings', title: 'Настройки', hint: 'Адрес сервера', icon: $r('sys.symbol.gearshape') }
  ] }
];

@Component
export struct AdminShell {
  @Consume('nav') nav: NavPathStack;
  @StorageProp('userName') userName: string = '';

  build() {
    Scroll() {
      Column({ space: GAP }) {
        Text('CARMAX').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
        Text('Панель администратора').fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        Text(this.userName).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        ForEach(MENU, (group: MenuGroup) => {
          Column({ space: 6 }) {
            if (group.title !== '') {
              Text(group.title).fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
            }
            ForEach(group.items, (item: MenuItem) => {
              Row({ space: GAP }) {
                SymbolGlyph(item.icon).fontSize(22).fontColor([$r('app.color.accent')])
                Column({ space: 2 }) {
                  Text(item.title).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
                  Text(item.hint).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                Text('›').fontSize(BODY_SIZE).fontColor($r('app.color.muted'))
              }
              .width('100%')
              .padding(GAP)
              .borderRadius(PANEL_RADIUS)
              .backgroundColor($r('app.color.panel'))
              .onClick(() => this.nav.pushPath({ name: item.page }))
            }, (item: MenuItem) => item.page)
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
        }, (group: MenuGroup) => group.title)
        AppButton({ label: 'Выйти', secondary: true, action: () => signOut() })
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
      .width('100%')
    }
    .align(Alignment.Top)
    .height('100%')
  }
}
