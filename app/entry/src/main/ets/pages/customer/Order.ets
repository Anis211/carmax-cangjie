import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { api, ApiError } from '../../core/ApiClient';
import {
  CartGroup, CartItemView, CartReply, CheckoutOption, CheckoutPrompt, CheckoutReply, CustomerCart
} from '../../core/Models';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';

const CART_PATH = '/api/account/cart';
const MAX_QUANTITY = 99;
const EDIT_OPTION = 'edit_cart';
const PROFILE_OPTION = 'open_profile';
const CART_ERRORS: Map<string, string> = new Map<string, string>([
  ['not_enough_stock', t('На складе меньше — количество не изменено.')],
  ['invalid_quantity', t('Такое количество заказать нельзя.')],
  ['cart_empty', t('Корзина пуста.')],
  ['cart_busy', t('Корзина меняется — попробуйте ещё раз.')]
]);

function errorText(e: Object): string {
  const data = (e as ApiError).data;
  const code = typeof data['code'] === 'string' ? data['code'] as string : '';
  return CART_ERRORS.get(code) ?? (e as ApiError).message;
}

function itemNote(item: CartItemView): string {
  const parts: string[] = [];
  if (item.city !== '') {
    parts.push(item.city);
  }
  if (item.delivery !== null) {
    parts.push(item.delivery);
  }
  if (item.availability.kind === 'unknown') {
    parts.push(t('наличие уточняется'));
  } else if (item.availability.kind === 'none') {
    parts.push(t('нет на складе'));
  }
  return parts.join(' · ');
}

@Component
export struct Order {
  @Consume('nav') nav: NavPathStack;
  @StorageProp('token') token: string = '';
  @State cart: CustomerCart | null = null;
  @State loading: boolean = true;
  @State busy: boolean = false;
  @State review: CheckoutPrompt | null = null;
  @State note: string = '';
  @State error: string = '';

  aboutToAppear(): void {
    if (this.token === '') {
      this.loading = false;
      return;
    }
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      this.cart = (await api<CartReply>('GET', CART_PATH, {})).cart;
    } catch (e) {
      this.error = errorText(e);
    } finally {
      this.loading = false;
    }
  }

  async change(item: CartItemView, quantity: number): Promise<void> {
    this.busy = true;
    try {
      const body: Record<string, Object> = quantity <= 0 ?
        { 'action': 'remove', 'itemId': item.id, 'mutationId': util.generateRandomUUID(true) } :
        { 'action': 'set_quantity', 'itemId': item.id, 'quantity': quantity, 'mutationId': util.generateRandomUUID(true) };
      this.cart = (await api<CartReply>('POST', CART_PATH, body)).cart;
      this.review = null;
    } catch (e) {
      promptAction.showToast({ message: errorText(e) });
    } finally {
      this.busy = false;
    }
  }

  show(reply: CheckoutReply): void {
    this.review = reply.prompt ?? null;
    this.note = reply.prompt === undefined ? (reply.message ?? '') : '';
  }

  async startCheckout(): Promise<void> {
    this.busy = true;
    try {
      this.show(await api<CheckoutReply>('POST', `${CART_PATH}/checkout`, { 'action': 'start' }));
    } catch (e) {
      promptAction.showToast({ message: errorText(e) });
    } finally {
      this.busy = false;
    }
  }

  async answer(option: CheckoutOption): Promise<void> {
    const prompt = this.review;
    if (prompt === null) {
      return;
    }
    if (option.id === PROFILE_OPTION) {
      promptAction.showToast({ message: t('Подтвердите номер телефона в профиле, затем оформите заказ ещё раз.') });
      this.nav.pop();
      return;
    }
    this.busy = true;
    try {
      const reply = await api<CheckoutReply>('POST', `${CART_PATH}/checkout`, {
        'action': 'answer', 'checkoutId': prompt.checkoutId, 'nonce': prompt.nonce, 'optionId': option.id
      });
      if (reply.status === 'stale' || reply.status === 'placing') {
        this.review = null;
        this.note = reply.status === 'placing' ? t('Заказ уже оформляется.') : t('Это оформление устарело — начните заново.');
      } else {
        this.show(reply);
      }
      if (reply.status === 'placed' || reply.openCart === true || option.id === EDIT_OPTION) {
        await this.load();
      }
    } catch (e) {
      promptAction.showToast({ message: errorText(e) });
    } finally {
      this.busy = false;
    }
  }

  @Builder
  itemCard(item: CartItemView) {
    Column({ space: 4 }) {
      Text(item.brand !== '' ? `${item.name} — ${item.brand}` : item.name).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.copy'))
      if (itemNote(item) !== '') {
        Text(itemNote(item)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      Row() {
        Counter() {
          Text(`${item.quantity}`).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        }
        .enableInc(!this.busy && item.quantity + item.multiplicity <= MAX_QUANTITY)
        .enableDec(!this.busy)
        .onInc(() => this.change(item, item.quantity + item.multiplicity))
        .onDec(() => this.change(item, item.quantity - item.multiplicity))
        Blank()
        Column() {
          if (item.listPrice !== null) {
            Text(formatMoney(item.listPrice * item.quantity)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              .decoration({ type: TextDecorationType.LineThrough })
          }
          Text(formatMoney(item.lineTotal)).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.token === '') {
            EmptyState({ title: t('Войдите, чтобы пользоваться корзиной'), text: t('Корзина хранится в вашем кабинете.'),
              actionLabel: t('Войти'), action: () => this.nav.pushPath({ name: 'SignIn' }) })
          } else if (this.loading) {
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
          } else if (this.error !== '') {
            EmptyState({ title: t('Корзина недоступна'), text: this.error, actionLabel: t('Повторить'), action: () => this.load() })
          } else if (this.cart === null || this.cart.lineCount === 0) {
            EmptyState({ title: t('Корзина пуста'), text: t('Добавьте запчасти из каталога.'), actionLabel: t('Открыть каталог'),
              action: () => this.nav.replacePath({ name: 'Catalog' }) })
          }
          if (this.cart !== null && this.cart.lineCount > 0) {
            ForEach(this.cart.groups, (group: CartGroup) => {
              Card() {
                if (group.label !== null) {
                  Text(`🚗 ${group.label}`).fontSize(CAPTION_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
                }
                ForEach(group.items, (item: CartItemView) => {
                  this.itemCard(item)
                }, (item: CartItemView) => `${item.id}:${item.quantity}`)
              }
            }, (group: CartGroup) => group.key)
            Card() {
              Row() {
                Text(t('Итого · {0} шт', this.cart.itemCount)).fontSize(HEADING_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
                Text(formatMoney(this.cart.total)).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.copy'))
              }
              .width('100%')
              Text(this.cart.deliveryNotice).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              if (this.review === null) {
                AppButton({ label: this.busy ? t('Проверяем…') : t('Оформить с Maxibot'), loading: this.busy,
                  action: () => this.startCheckout() })
              }
            }
          }
          if (this.review !== null) {
            Card() {
              Text(this.review.text).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
              ForEach(this.review.options, (option: CheckoutOption, index: number) => {
                AppButton({ label: option.label, secondary: index > 0, ready: !this.busy, action: () => this.answer(option) })
              }, (option: CheckoutOption) => option.id)
            }
          }
          if (this.note !== '') {
            Card() {
              Text(this.note).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
            }
          }
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Корзина'))
    .backgroundColor($r('app.color.ground'))
  }
}
