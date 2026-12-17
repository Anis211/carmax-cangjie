import { t } from '../../core/I18n';
import { api, ApiError } from '../../core/ApiClient';
import {
  CatalogAttribute, CatalogCar, CatalogNode, CatalogPlace, CatalogUnit, PartQuery, TreeNode, UnitPart, UnitPartsResult,
  UnitsResult, VehicleCatalog
} from '../../core/Models';
import {
  BODY_SIZE, CAPTION_SIZE, CODE_LETTER_SPACING, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING, PANEL_RADIUS
} from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';

const VIN_LENGTH = 17;
const THUMBNAIL_SIZE = 64;
const CODE_WIDTH = 32;
const ERRORS: Map<string, string> = new Map<string, string>([
  ['vin_not_resolved', t('Каталог не распознал этот VIN. Проверьте символы — часто путают 0 и O, 1 и I. Если это номер детали, найдите его как артикул.')],
  ['vin_not_found', t('Каталог не распознал этот VIN. Проверьте символы — часто путают 0 и O, 1 и I. Если это номер детали, найдите его как артикул.')],
  ['invalid_vin', t('VIN должен состоять из 17 латинских букв и цифр (без I, O и Q).')],
  ['rate_limited', t('Каталог временно ограничил поиск для вашего аккаунта. Попробуйте через минуту.')],
  ['Too many requests', t('Каталог временно ограничил поиск для вашего аккаунта. Попробуйте через минуту.')],
  ['unit_handle_expired', t('Узел устарел. Вернитесь к списку узлов и откройте его снова.')]
]);

function codeOf(e: Object): string {
  const data = (e as ApiError).data as Record<string, Object> | undefined;
  return data !== undefined && typeof data['code'] === 'string' ? data['code'] as string : (e as ApiError).message;
}

export function explain(e: Object): string {
  return ERRORS.get(codeOf(e)) ?? t('Каталог сейчас недоступен. Это не связано с вашим VIN — попробуйте ещё раз.');
}

function treeOf(catalog: VehicleCatalog): TreeNode[] {
  const lift = (prefix: string, node: CatalogNode): TreeNode => ({
    id: `${prefix}:${node.id}`, sourceId: node.id, name: node.name,
    parentId: node.parentId !== '' ? `${prefix}:${node.parentId}` : '', isLink: node.isLink
  });
  return catalog.categories.map((node: CatalogNode) => lift('c', node))
    .concat(catalog.groups.map((node: CatalogNode) => lift('g', node)));
}

function carLabel(car: CatalogCar): string {
  return `${car.brand} ${car.name}`.trim();
}

@Builder
function row(title: string, subtitle: string, action: () => void) {
  Row({ space: GAP }) {
    Column({ space: 2 }) {
      Text(title).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
      if (subtitle !== '') {
        Text(subtitle).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
    Text('›').fontSize(HEADING_SIZE).fontColor($r('app.color.accent_text'))
  }
  .width('100%')
  .constraintSize({ minHeight: CONTROL_HEIGHT })
  .onClick(action)
}

@Component
export struct Catalog {
  @Consume('nav') nav: NavPathStack;
  @Prop vin: string = '';
  @State typed: string = '';
  @State shownVin: string = '';
  @State car: CatalogCar | null = null;
  @State nodes: TreeNode[] = [];
  @State trail: TreeNode[] = [];
  @State error: string = '';
  @State loading: boolean = false;

  aboutToAppear(): void {
    if (this.vin !== '') {
      this.load(this.vin);
    }
  }

  async load(vin: string): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const result = await api<VehicleCatalog>('POST', '/api/account/catalog/vehicle', { 'vin': vin });
      this.car = result.car;
      this.nodes = treeOf(result);
      this.shownVin = vin;
      this.trail = [];
    } catch (e) {
      this.error = explain(e);
    } finally {
      this.loading = false;
    }
  }

  level(): TreeNode[] {
    const parent = this.trail.length > 0 ? this.trail[this.trail.length - 1].id : '';
    return this.nodes.filter((node: TreeNode) => node.parentId === parent);
  }

  open(node: TreeNode): void {
    if (node.isLink && this.car !== null) {
      const place: CatalogPlace = { vin: this.shownVin, label: carLabel(this.car), node: node, unit: null };
      this.nav.pushPath({ name: 'CatalogUnits', param: place });
    } else {
      this.trail = this.trail.concat([node]);
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.car === null) {
            Text(t('Каталог подбирается по VIN: так показываются только детали вашего автомобиля.'))
              .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            TextInput({ text: this.typed, placeholder: t('VIN из 17 символов') })
              .maxLength(VIN_LENGTH)
              .letterSpacing(CODE_LETTER_SPACING / 4)
              .height(CONTROL_HEIGHT)
              .borderRadius(CONTROL_RADIUS)
              .onChange((value: string) => this.typed = value.toUpperCase().replace(/[^A-Z0-9]/g, ''))
              .onSubmit(() => this.load(this.typed))
            AppButton({ label: this.loading ? t('Определяем автомобиль…') : t('Открыть каталог'), loading: this.loading,
              ready: this.typed.length === VIN_LENGTH, action: () => this.load(this.typed) })
          } else {
            Card() {
              Text(carLabel(this.car)).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
              Text(this.shownVin).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              ForEach(this.car.attributes, (attribute: CatalogAttribute) => {
                Text(`${attribute.name}: ${attribute.value}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
              }, (attribute: CatalogAttribute) => `${attribute.key}:${attribute.name}`)
            }
            if (this.trail.length > 0) {
              Text(`‹ ${this.trail.map((node: TreeNode) => node.name).join(' › ')}`)
                .fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .constraintSize({ minHeight: CONTROL_HEIGHT })
                .onClick(() => this.trail = this.trail.slice(0, this.trail.length - 1))
            }
            Card() {
              ForEach(this.level(), (node: TreeNode) => {
                row(node.name, node.isLink ? t('Узлы и схемы') : '', () => this.open(node))
              }, (node: TreeNode) => node.id)
            }
            AppButton({ label: t('Другой VIN'), secondary: true, action: () => {
              this.car = null;
              this.nodes = [];
            } })
          }
          if (this.error !== '') {
            Text(this.error).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
          }
        }
        .padding(PAGE_PADDING)
        .alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(t('Каталог запчастей'))
    .menus([{ value: t('Корзина'), action: () => this.nav.pushPath({ name: 'Order' }) }])
    .backgroundColor($r('app.color.ground'))
  }
}

@Component
export struct CatalogUnits {
  @Consume('nav') nav: NavPathStack;
  @Prop place: CatalogPlace;
  @State units: CatalogUnit[] = [];
  @State error: string = '';
  @State loading: boolean = true;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    const node = this.place.node;
    try {
      this.units = (await api<UnitsResult>('POST', '/api/account/catalog/group', {
        'vin': this.place.vin, 'groupId': node?.sourceId ?? '',
        'parentGroupId': node !== null && node.parentId !== '' ? node.parentId.slice(2) : ''
      })).units;
    } catch (e) {
      this.error = explain(e);
    } finally {
      this.loading = false;
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.loading) {
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
          } else if (this.error !== '') {
            EmptyState({ title: t('Не удалось загрузить узлы этого раздела'), text: this.error, actionLabel: t('Повторить'),
              action: () => this.load() })
          } else if (this.units.length === 0) {
            EmptyState({ title: t('В этом разделе нет узлов'), text: t('Вернитесь и выберите другой раздел.') })
          }
          ForEach(this.units, (unit: CatalogUnit) => {
            Row({ space: GAP }) {
              if (unit.imageUrl !== null) {
                Image(unit.imageUrl).width(THUMBNAIL_SIZE).height(THUMBNAIL_SIZE).objectFit(ImageFit.Contain)
                  .borderRadius(CONTROL_RADIUS).backgroundColor(Color.White)
              }
              Text(unit.name !== '' ? unit.name : t('Узел без названия')).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                .layoutWeight(1)
              Text('›').fontSize(HEADING_SIZE).fontColor($r('app.color.accent_text'))
            }
            .width('100%')
            .padding(GAP)
            .borderRadius(PANEL_RADIUS)
            .backgroundColor($r('app.color.panel'))
            .onClick(() => {
              const next: CatalogPlace = { vin: this.place.vin, label: this.place.label, node: this.place.node, unit: unit };
              this.nav.pushPath({ name: 'CatalogUnit', param: next });
            })
          }, (unit: CatalogUnit) => unit.id)
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(this.place.node?.name ?? t('Узлы'))
    .backgroundColor($r('app.color.ground'))
  }
}

@Component
export struct CatalogUnitPage {
  @Consume('nav') nav: NavPathStack;
  @Prop place: CatalogPlace;
  @State parts: UnitPart[] = [];
  @State image: string | null = null;
  @State active: string = '';
  @State error: string = '';
  @State loading: boolean = true;

  aboutToAppear(): void {
    this.image = this.place.unit?.imageUrl ?? null;
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const result = await api<UnitPartsResult>('POST', '/api/account/catalog/unit',
        { 'vin': this.place.vin, 'unitId': this.place.unit?.id ?? '' });
      this.parts = result.parts;
      this.image = result.unit.imageUrl ?? this.image;
    } catch (e) {
      this.error = explain(e);
    } finally {
      this.loading = false;
    }
  }

  pick(part: UnitPart): void {
    const query: PartQuery = { guid: part.nsiPartId, name: part.name, vin: this.place.vin, label: this.place.label };
    this.nav.pushPath({ name: 'PartPage', param: query });
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.image !== null) {
            Image(this.image).width('100%').objectFit(ImageFit.Contain).borderRadius(PANEL_RADIUS)
              .backgroundColor(Color.White)
          }
          if (this.loading) {
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
          } else if (this.error !== '') {
            EmptyState({ title: t('Не удалось загрузить детали узла'), text: this.error, actionLabel: t('Повторить'),
              action: () => this.load() })
          } else if (this.parts.length === 0) {
            EmptyState({ title: t('Деталей нет'), text: t('Каталог не вернул деталей для этого узла.') })
          }
          Card() {
            ForEach(this.parts, (part: UnitPart) => {
              Row({ space: GAP }) {
                Text(part.codeOnImage !== '' ? part.codeOnImage : '—').width(CODE_WIDTH).fontSize(CAPTION_SIZE)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(this.active !== '' && this.active === part.codeOnImage ? $r('app.color.accent_text') :
                    $r('app.color.muted'))
                Text(part.name !== '' ? part.name : t('Деталь без названия')).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                  .layoutWeight(1)
                if (part.nsiPartId !== '') {
                  Text(t('Предложения ›')).fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                }
              }
              .width('100%')
              .constraintSize({ minHeight: CONTROL_HEIGHT })
              .onTouch((event: TouchEvent) => {
                this.active = event.type === TouchType.Down ? part.codeOnImage : '';
              })
              .onClick(() => {
                if (part.nsiPartId !== '') {
                  this.pick(part);
                }
              })
            }, (part: UnitPart, index: number) => `${part.nsiPartId || part.oemCode}:${index}`)
          }
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(this.place.unit?.name ?? t('Узел'))
    .backgroundColor($r('app.color.ground'))
  }
}
