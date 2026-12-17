import { t } from '../../core/I18n';
import { api, ApiError } from '../../core/ApiClient';
import { VinCar, VinLookup } from '../../core/Models';
import {
  BODY_SIZE, CAPTION_SIZE, CODE_LETTER_SPACING, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING
} from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { AddVehicleDialog } from './AddVehicleDialog';

const VIN_LENGTH = 17;
const REASONS: Map<string, string> = new Map<string, string>([
  ['invalid_vin', t('VIN должен состоять из 17 латинских букв и цифр без I, O и Q.')],
  ['not_recognized', t('Производитель по этому VIN не найден. Добавьте автомобиль вручную.')]
]);

@Component
export struct Vin {
  @Consume('nav') nav: NavPathStack;
  @State vin: string = '';
  @State car: VinCar | null = null;
  @State error: string = '';
  @State loading: boolean = false;
  private dialog: CustomDialogController = new CustomDialogController({
    builder: AddVehicleDialog({ initialVin: () => this.vin, added: () => this.nav.pop() }),
    autoCancel: true
  });

  async lookup(): Promise<void> {
    this.loading = true;
    this.error = '';
    this.car = null;
    try {
      this.car = (await api<VinLookup>('POST', '/api/account/vin-lookup', { 'vin': this.vin })).car;
    } catch (e) {
      const message = (e as ApiError).message;
      this.error = REASONS.get(message) ?? message;
    } finally {
      this.loading = false;
    }
  }

  build() {
    NavDestination() {
      Column({ space: GAP }) {
        Text(t('Введите VIN, чтобы определить автомобиль и подобрать совместимые запчасти.'))
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        TextInput({ text: this.vin, placeholder: t('VIN из 17 символов') })
          .maxLength(VIN_LENGTH)
          .letterSpacing(CODE_LETTER_SPACING / 4)
          .height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS)
          .onChange((value: string) => this.vin = value.toUpperCase().replace(/[^A-Z0-9]/g, ''))
          .onSubmit(() => this.lookup())
        AppButton({ label: this.loading ? t('Ищем…') : t('Найти автомобиль'), loading: this.loading,
          ready: this.vin.length === VIN_LENGTH, action: () => this.lookup() })
        if (this.error !== '') {
          Text(this.error).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
        }
        if (this.car !== null) {
          Card() {
            Text(this.car.make).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
            Text(this.car.year !== null ? t('Модельный год {0}', this.car.year) : t('Год не определён'))
              .fontSize(BODY_SIZE).fontColor($r('app.color.copy_soft'))
            Text(this.car.vin).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            AppButton({ label: t('Добавить в гараж'), action: (): void => this.dialog.open() })
            AppButton({ label: t('Открыть каталог'), secondary: true,
              action: () => this.nav.pushPath({ name: 'Catalog', param: this.car?.vin ?? this.vin }) })
          }
        }
      }
      .padding(PAGE_PADDING)
      .alignItems(HorizontalAlign.Start)
    }
    .title(t('Поиск по VIN'))
    .backgroundColor($r('app.color.ground'))
  }
}
