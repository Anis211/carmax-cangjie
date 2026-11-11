import { api, ApiError } from '../../core/ApiClient';
import {
  CatalogGroup, CatalogPlace, CatalogResult, CatalogUnit, CatalogVehicle, PartQuery, UnitPart, UnitPartsResult, UnitsResult
} from '../../core/Models';
import {
  BODY_SIZE, CAPTION_SIZE, CODE_LETTER_SPACING, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING, PANEL_RADIUS
} from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';

const VIN_LENGTH = 17;
const THUMBNAIL_SIZE = 64;
const ERRORS: Map<string, string> = new Map<string, string>([
  ['invalid_vin', 'VIN должен состоять из 17 латинских букв и цифр без I, O и Q.'],
  ['vin_not_found', 'Rossko не нашёл автомобиль с таким VIN.'],
  ['unit_not_found', 'Узел устарел. Вернитесь к списку узлов и откройте его снова.']
]);

function explain(e: Object): string {
  const message = (e as ApiError).message;
  return ERRORS.get(message) ?? message;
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
  @State vehicle: CatalogVehicle | null = null;
  @State groups: CatalogGroup[] = [];
  @State trail: CatalogGroup[] = [];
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
      const result = await api<CatalogResult>('POST', '/api/catalog/vehicle', { 'vin': vin });
      this.vehicle = result.vehicle;
      this.groups = result.groups;
      this.trail = [];
    } catch (e) {
      this.error = explain(e);
    } finally {
      this.loading = false;
    }
  }

  level(): CatalogGroup[] {
    const parent = this.trail.length > 0 ? this.trail[this.trail.length - 1].id : null;
    return this.groups.filter((group: CatalogGroup) => group.parent_id === parent);
  }

  open(group: CatalogGroup): void {
    if (group.is_link && this.vehicle !== null) {
      const place: CatalogPlace = { vin: this.vehicle.vin, group: group, unit: null };
      this.nav.pushPath({ name: 'CatalogUnits', param: place });
    } else {
      this.trail = this.trail.concat([group]);
    }
  }

  build() {
    NavDestination() {
      Scroll() {
        Column({ space: GAP }) {
          if (this.vehicle === null) {
            Text('Каталог подбирается по VIN: так показываются только детали вашего автомобиля.')
              .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            TextInput({ text: this.typed, placeholder: 'VIN из 17 символов' })
              .maxLength(VIN_LENGTH)
              .letterSpacing(CODE_LETTER_SPACING / 4)
              .height(CONTROL_HEIGHT)
              .borderRadius(CONTROL_RADIUS)
              .onChange((value: string) => this.typed = value.toUpperCase().replace(/[^A-Z0-9]/g, ''))
              .onSubmit(() => this.load(this.typed))
            AppButton({ label: this.loading ? 'Ищем…' : 'Открыть каталог', loading: this.loading,
              ready: this.typed.length === VIN_LENGTH, action: () => this.load(this.typed) })
          } else {
            Card() {
              Text(`${this.vehicle.make} ${this.vehicle.model}`).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.copy'))
              Text(this.vehicle.year !== null ? `${this.vehicle.year} · ${this.vehicle.vin}` : this.vehicle.vin)
                .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            }
            if (this.trail.length > 0) {
              Text(`‹ ${this.trail.map((group: CatalogGroup) => group.name).join(' › ')}`)
                .fontSize(CAPTION_SIZE).fontColor($r('app.color.accent_text'))
                .constraintSize({ minHeight: CONTROL_HEIGHT })
                .onClick(() => this.trail = this.trail.slice(0, this.trail.length - 1))
            }
            Card() {
              ForEach(this.level(), (group: CatalogGroup) => {
                row(group.name, group.is_link ? 'Узлы и схемы' : '', () => this.open(group))
              }, (group: CatalogGroup) => group.id)
            }
          }
          if (this.loading && this.vehicle !== null) {
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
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
    .title('Каталог запчастей')
    .menus([{ value: 'Корзина', action: () => this.nav.pushPath({ name: 'Order' }) }])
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
    try {
      this.units = (await api<UnitsResult>('POST', '/api/catalog/units',
        { 'vin': this.place.vin, 'group_id': this.place.group?.id ?? '' })).units;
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
            EmptyState({ title: 'Узлы недоступны', text: this.error, actionLabel: 'Повторить', action: () => this.load() })
          } else if (this.units.length === 0) {
            EmptyState({ title: 'В этой группе нет узлов', text: 'Вернитесь и выберите другую группу.' })
          }
          ForEach(this.units, (unit: CatalogUnit) => {
            Row({ space: GAP }) {
              if (unit.image_url !== null) {
                Image(unit.image_url).width(THUMBNAIL_SIZE).height(THUMBNAIL_SIZE).objectFit(ImageFit.Contain)
                  .borderRadius(CONTROL_RADIUS).backgroundColor(Color.White)
              }
              Text(unit.name).fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
              Text('›').fontSize(HEADING_SIZE).fontColor($r('app.color.accent_text'))
            }
            .width('100%')
            .padding(GAP)
            .borderRadius(PANEL_RADIUS)
            .backgroundColor($r('app.color.panel'))
            .onClick(() => {
              const next: CatalogPlace = { vin: this.place.vin, group: this.place.group, unit: unit };
              this.nav.pushPath({ name: 'CatalogUnit', param: next });
            })
          }, (unit: CatalogUnit) => unit.id)
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(this.place.group?.name ?? 'Узлы')
    .backgroundColor($r('app.color.ground'))
  }
}

@Component
export struct CatalogUnitPage {
  @Consume('nav') nav: NavPathStack;
  @Prop place: CatalogPlace;
  @State parts: UnitPart[] = [];
  @State image: string | null = null;
  @State error: string = '';
  @State loading: boolean = true;

  aboutToAppear(): void {
    this.image = this.place.unit?.image_url ?? null;
    this.load();
  }

  async load(): Promise<void> {
    try {
      const result = await api<UnitPartsResult>('POST', '/api/catalog/parts',
        { 'vin': this.place.vin, 'unit_id': this.place.unit?.id ?? '' });
      this.parts = result.parts;
      this.image = result.unit.image_url ?? this.image;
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
          if (this.image !== null) {
            Image(this.image).width('100%').objectFit(ImageFit.Contain).borderRadius(PANEL_RADIUS)
              .backgroundColor(Color.White)
          }
          if (this.loading) {
            LoadingProgress().width(48).height(48).color($r('app.color.accent'))
          } else if (this.error !== '') {
            EmptyState({ title: 'Детали недоступны', text: this.error, actionLabel: 'Повторить', action: () => this.load() })
          }
          Card() {
            ForEach(this.parts, (part: UnitPart) => {
              row(part.code !== '' ? `${part.code} · ${part.name}` : part.name, part.article, () => {
                const query: PartQuery = { article: part.article, name: part.name };
                this.nav.pushPath({ name: 'PartPage', param: query });
              })
            }, (part: UnitPart) => `${part.code}:${part.article}`)
          }
        }
        .padding(PAGE_PADDING)
      }
      .align(Alignment.Top)
      .height('100%')
    }
    .title(this.place.unit?.name ?? 'Узел')
    .backgroundColor($r('app.color.ground'))
  }
}
