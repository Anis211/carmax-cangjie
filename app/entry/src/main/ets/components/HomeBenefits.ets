import { common, Want } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { LoyaltyTier } from '../core/Models';
import { formatMoney, pluralRu } from '../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, PAGE_PADDING, PANEL_RADIUS, TITLE_SIZE } from '../core/Theme';
import { api } from '../core/ApiClient';
import { AppButton } from './AppButton';
import { Card } from './Card';

const REPAIR_DISCOUNT_PERCENT = 5;
const BENEFIT_COLUMNS = '1fr 1fr';

interface Benefit {
  id: string;
  icon: Resource;
  title: string;
  paragraphs: string[];
  contacts: boolean;
  ladder: boolean;
}

interface Contact {
  id: string;
  label: string;
  display: string;
  whatsapp: string;
  tel: string;
}

interface InstagramLink {
  handle: string;
  href: string;
}

export interface ShopContacts {
  phones: Contact[];
  instagram: InstagramLink;
  email: string | null;
  workHours: string;
  address: string | null;
}

interface ContactsResponse {
  contacts: ShopContacts;
}

interface Figure {
  value: string;
  caption: string;
}

const CONTACTS_KEY = 'shopContacts';
const DEFAULT_CONTACTS: ShopContacts = {
  phones: [
    { id: 'parts', label: 'Подбор запчастей', display: '+7 701 300 5755', whatsapp: 'https://wa.me/77013005755',
      tel: 'tel:+77013005755' },
    { id: 'app', label: 'Помощь по приложению', display: '+7 771 528 6005', whatsapp: 'https://wa.me/77715286005',
      tel: 'tel:+77715286005' }
  ],
  instagram: { handle: 'lim_auto_service', href: 'https://instagram.com/lim_auto_service' },
  email: null,
  workHours: 'Пн–Пт: 9:00–18:00',
  address: null
};

export async function loadShopContacts(): Promise<void> {
  try {
    const reply = await api<ContactsResponse>('GET', '/api/shop/contacts');
    if (reply.contacts && reply.contacts.phones.length > 0) {
      AppStorage.setOrCreate<ShopContacts>(CONTACTS_KEY, reply.contacts);
    }
  } catch (error) {
    console.warn(`[ShopContacts] using defaults: ${error}`);
  }
}
const COMPANY_FIGURES: Figure[] = [
  { value: '20 лет', caption: 'снабжаем запчастями жителей Астаны' },
  { value: 'Подбор по VIN', caption: 'находим запчасти по VIN автомобиля или артикулу детали' },
  { value: 'Запчасти + установка', caption: 'покупайте запчасти в CARMAX и устанавливайте в нашем сервисе' }
];
const BENEFITS: Benefit[] = [
  { id: 'stock', icon: $r('sys.symbol.storagebox'), title: 'Запчасти всегда в наличии', contacts: false, ladder: false,
    paragraphs: ['Подбираем запчасти по VIN или по марке и модели вашего автомобиля — среди складов наших поставщиков.',
      'Maxibot показывает найденные варианты с ценой и тем, где деталь находится. Если нужной детали нет, предложим аналог.'] },
  { id: 'repair-discount', icon: $r('sys.symbol.percent_coupon'), title: 'Скидка на запчасти при замене в нашем сервисе', contacts: false,
    ladder: false, paragraphs: [`Если замену запчасти делаем у нас в сервисе, в предложении действует скидка за ремонт в нашем ` +
      `сервисе — ${REPAIR_DISCOUNT_PERCENT}%.`, 'Перед подбором Maxibot спросит, будете ли вы делать ремонт у нас в сервисе. ' +
      'Рядом с вашей ценой вы увидите зачёркнутую обычную цену.'] },
  { id: 'experts', icon: $r('sys.symbol.headphones'), title: 'Помощь экспертов 24/7', contacts: true, ladder: false,
    paragraphs: ['Maxibot на вкладке «Maxibot» отвечает о запчастях, совместимости и ценах в любое время.',
      'Чтобы поговорить со специалистом, напишите нам в WhatsApp: один номер — для подбора запчастей, другой — для помощи по ' +
        'приложению.'] },
  { id: 'fast', icon: $r('sys.symbol.timer'), title: 'Быстрая замена', contacts: false, ladder: false,
    paragraphs: ['Запишитесь на ремонт через Maxibot — запись появится на главной странице в блоке «Запись на ремонт».',
      'Запчасти, заказанные для ремонта, привязываются к вашему визиту, а ход работ видно онлайн на вкладке «Ремонт онлайн».'] },
  { id: 'budget', icon: $r('sys.symbol.wallet'), title: 'Запчасти на любой кошелёк', contacts: false, ladder: false,
    paragraphs: ['На одну деталь Maxibot показывает и оригинал, и аналоги, сгруппированные по стране производителя.',
      'У каждого варианта своя цена — выбирайте то, что подходит по бюджету.'] },
  { id: 'card', icon: $r('sys.symbol.creditcard'), title: 'Дисконтная карта для постоянных клиентов', contacts: false,
    ladder: true, paragraphs: ['Карта выдаётся с первой покупки и даёт настоящую скидку: процент вычитается из цены запчастей, ' +
      'а на ремонт — из итоговой суммы визита.', 'Покупками считаются выполненные заказы запчастей и завершённые визиты в ' +
      'сервис. Следующий уровень открывается по числу покупок или по сумме — что наступит раньше.'] }
];

function purchases(count: number): string {
  return `${count} ${pluralRu(count, 'покупка', 'покупки', 'покупок')}`;
}

function ladderCondition(tier: LoyaltyTier): string {
  if (tier.spend === null) {
    return `с ${tier.purchases === 1 ? 'первой покупки' : purchases(tier.purchases)}`;
  }
  return `${purchases(tier.purchases)} или ${formatMoney(tier.spend)}`;
}

function openLink(context: common.UIAbilityContext, uri: string): void {
  const want: Want = { action: 'ohos.want.action.viewData', uri: uri };
  context.startAbility(want).catch(() => {
    promptAction.showToast({ message: 'Не удалось открыть ссылку' });
  });
}

@Component
export struct ContactLinks {
  @StorageProp('shopContacts') contacts: ShopContacts = DEFAULT_CONTACTS;

  build() {
    Column({ space: GAP }) {
      Row({ space: GAP }) {
        Column() {
          Text('Instagram').fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
          Text(this.contacts.instagram.handle).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .onClick(() => openLink(getContext(this) as common.UIAbilityContext, this.contacts.instagram.href))
      ForEach(this.contacts.phones, (contact: Contact) => {
        Row({ space: GAP }) {
          Column() {
            Text(`${contact.label} · WhatsApp`).fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
            Text(contact.display).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .onClick(() => openLink(getContext(this) as common.UIAbilityContext, contact.whatsapp))
          Text('Позвонить').fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
            .onClick(() => openLink(getContext(this) as common.UIAbilityContext, contact.tel))
        }
        .width('100%')
      }, (contact: Contact) => contact.id)
      Text(this.contacts.workHours).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      if (this.contacts.email !== null) {
        Text(this.contacts.email).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
          .onClick(() => openLink(getContext(this) as common.UIAbilityContext, `mailto:${this.contacts.email}`))
      }
      if (this.contacts.address !== null) {
        Text(this.contacts.address).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}

@Component
export struct HomeBenefits {
  @Prop tiers: LoyaltyTier[] = [];
  askMaxibot: () => void = () => {};
  @State open: Benefit | null = null;
  @State showing: boolean = false;
  @StorageProp('shopContacts') contacts: ShopContacts = DEFAULT_CONTACTS;

  aboutToAppear(): void {
    loadShopContacts();
  }

  @Builder
  benefitSheet() {
    Scroll() {
      Column({ space: GAP }) {
        if (this.open !== null) {
          Text(this.open.title).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          ForEach(this.open.paragraphs, (paragraph: string) => {
            Text(paragraph).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
          }, (paragraph: string) => paragraph)
          if (this.open.ladder) {
            ForEach(this.tiers, (tier: LoyaltyTier) => {
              Row({ space: GAP }) {
                Text(tier.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy')).layoutWeight(1)
                Text(`${tier.percent}%`).fontSize(BODY_SIZE).fontColor($r('app.color.accent_text'))
              }
              .width('100%')
              Text(ladderCondition(tier)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            }, (tier: LoyaltyTier) => tier.key)
          }
          if (this.open.contacts) {
            ContactLinks()
          }
        }
      }
      .padding(PAGE_PADDING)
      .alignItems(HorizontalAlign.Start)
    }
  }

  build() {
    Column({ space: GAP }) {
      Grid() {
        ForEach(BENEFITS, (benefit: Benefit) => {
          GridItem() {
            Column({ space: GAP / 2 }) {
              SymbolGlyph(benefit.icon).fontSize(HEADING_SIZE).fontColor([$r('app.color.accent')])
              Text(benefit.title).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .height('100%')
            .padding(GAP)
            .borderRadius(PANEL_RADIUS)
            .backgroundColor($r('app.color.panel'))
            .onClick(() => {
              this.open = benefit;
              this.showing = true;
            })
          }
        }, (benefit: Benefit) => benefit.id)
      }
      .columnsTemplate(BENEFIT_COLUMNS)
      .columnsGap(GAP)
      .rowsGap(GAP)
      .width('100%')
      .height(3 * 112 + 2 * GAP)
      Row({ space: GAP }) {
        ForEach(COMPANY_FIGURES, (figure: Figure) => {
          Column({ space: 2 }) {
            Text(figure.value).fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            Text(figure.caption).fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }, (figure: Figure) => figure.value)
      }
      .width('100%')
      Card() {
        Text('Не знаете, какую запчасть выбрать?').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        Text('Специалисты CARMAX помогут подобрать подходящие запчасти для вашего автомобиля с учётом марки, модели и бюджета.')
          .fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        AppButton({ label: 'Обратиться к эксперту', action: () => openLink(getContext(this) as common.UIAbilityContext,
          this.contacts.phones[0].whatsapp) })
        Text(`WhatsApp · ${this.contacts.phones[0].label} ${this.contacts.phones[0].display} · или спросите Maxibot`)
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).onClick(() => this.askMaxibot())
      }
      Card() {
        Text('CARMAX').fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
        Text('О нас').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        Text('Контакты').fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
        ContactLinks()
      }
    }
    .width('100%')
    .bindSheet($$this.showing, this.benefitSheet(), { detents: [SheetSize.MEDIUM, SheetSize.LARGE] })
  }
}
