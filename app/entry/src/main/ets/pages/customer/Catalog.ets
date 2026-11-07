import { api, ApiError } from '../../core/ApiClient';
import { CatalogCategory, CatalogPart, CatalogResult, CatalogUnit } from '../../core/Models';
import { formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';

@Component
export struct Catalog {
  @Consume('nav') nav: NavPathStack;
  @State categories: CatalogCategory[] = [];
  @State open: string = '';
  @State error: string = '';
  @State loading: boolean = true;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    try {
      this.categories = (await api<CatalogResult>('GET', '/api/catalog')).categories;
      this.open = this.categories.length > 0 ? this.categories[0].name : '';
    } catch (e) {
      this.error = (e as ApiError).message;
    } finally {
      this.loading = false;
    }
  }

  @Builder
  part(part: CatalogPart) {
    Row({ space: GAP }) {
      Column({ space: 2 }) {
        Text(part.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
        Text(`${part.brand} · ${part.article}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text(formatMoney(part.price)).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium).fontColor($r('app.color.copy'))
    }
    .width('100%')
    .constraintSize({ minHeight: CONTROL_HEIGHT })
    .onClick(() => this.nav.pushPath({ name: 'PartPage', param: part }))
  }

  @Builder
  category(category: CatalogCategory) {
    Card() {
      Row() {
        Text(category.name).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          .layoutWeight(1)
        Text(this.open === category.name ? '−' : '+').fontSize(HEADING_SIZE).fontColor($r('app.color.accent_text'))
      }
      .width('100%')
      .height(CONTROL_HEIGHT)
      .accessibilityText(`${category.name}, ${this.open === category.name ? 'свернуть' : 'развернуть'}`)
      .onClick(() => this.open = this.open === category.name ? '' : category.name)
      if (this.open === category.name) {
        ForEach(category.units, (unit: CatalogUnit) => {
          Text(unit.name).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text')).margin({ top: GAP })
          ForEach(unit.parts, (part: CatalogPart) => {
            this.part(part)
          }, (part: CatalogPart) => `${part.id}`)
        }, (unit: CatalogUnit) => unit.name)
      }
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.loading) {
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
          } else if (this.error !== '') {
            EmptyState({ title: 'Каталог недоступен', text: this.error, actionLabel: 'Повторить',
              action: () => this.load() })
          }
          ForEach(this.categories, (category: CatalogCategory) => {
            this.category(category)
          }, (category: CatalogCategory) => category.name)
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title('Каталог запчастей')
    .menus([{ value: 'Корзина', action: () => this.nav.pushPath({ name: 'Order' }) }])
    .backgroundColor($r('app.color.ground'))
  }
}
