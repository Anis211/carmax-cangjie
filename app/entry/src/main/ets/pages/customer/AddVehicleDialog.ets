import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api, ApiError } from '../../core/ApiClient';
import { VinLookup } from '../../core/Models';
import { CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, HEADING_SIZE, PAGE_PADDING } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';

const VIN_LENGTH = 17;

@CustomDialog
export struct AddVehicleDialog {
  controller?: CustomDialogController;
  added: () => void = () => {
  };
  initialVin: () => string = () => '';
  @State vin: string = '';
  @State make: string = '';
  @State model: string = '';
  @State year: string = '';
  @State mileage: string = '';
  @State plate: string = '';
  @State hint: string = '';
  @State error: string = '';
  @State saving: boolean = false;

  aboutToAppear(): void {
    this.vin = this.initialVin();
    if (this.vin.length === VIN_LENGTH) {
      this.lookup();
    }
  }

  async lookup(): Promise<void> {
    this.hint = t('Ищем автомобиль по VIN…');
    try {
      const found = await api<VinLookup>('POST', '/api/account/vin-lookup', { 'vin': this.vin });
      this.make = this.make === '' ? found.car.make : this.make;
      this.year = this.year === '' && found.car.year !== null ? `${found.car.year}` : this.year;
      this.hint = t('Найдено: {0}{1}. Укажите модель.', found.car.make, found.car.year !== null ? `, ${found.car.year}` : '');
    } catch (e) {
      this.hint = t('Марку не удалось определить по VIN. Заполните поля вручную.');
    }
  }

  async save(): Promise<void> {
    this.saving = true;
    this.error = '';
    const body: Record<string, Object> = {
      'vin': this.vin, 'make': this.make, 'model': this.model, 'year': Number(this.year), 'license_plate': this.plate
    };
    if (this.mileage !== '') {
      body['mileage'] = Number(this.mileage);
    }
    try {
      await api<Object>('POST', '/api/account/vehicles', body);
      promptAction.showToast({ message: t('Автомобиль добавлен в гараж') });
      this.added();
      this.controller?.close();
    } catch (e) {
      this.error = (e as ApiError).message;
    } finally {
      this.saving = false;
    }
  }

  @Builder
  field(label: string, value: string, placeholder: string, type: InputType, maxLength: number,
    change: (value: string) => void) {
    Text(label).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    TextInput({ text: value, placeholder: placeholder })
      .type(type)
      .maxLength(maxLength)
      .height(CONTROL_HEIGHT)
      .borderRadius(CONTROL_RADIUS)
      .onChange(change)
  }

  build() {
    Scroll() {
      Column({ space: 6 }) {
        Text(t('Добавить автомобиль')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
          .margin({ bottom: GAP })
        this.field('VIN', this.vin, 'XW8ZZZ61ZKG000000', InputType.Normal, VIN_LENGTH, (value: string) => {
          this.vin = value.toUpperCase().replace(/[^A-Z0-9]/g, '');
          if (this.vin.length === VIN_LENGTH) {
            this.lookup();
          }
        })
        if (this.hint !== '') {
          Text(this.hint).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        }
        this.field(t('Марка'), this.make, 'Toyota', InputType.Normal, 80, (value: string) => this.make = value)
        this.field(t('Модель'), this.model, 'Camry', InputType.Normal, 80, (value: string) => this.model = value)
        this.field(t('Год выпуска'), this.year, '2019', InputType.Number, 4, (value: string) => this.year = value)
        this.field(t('Пробег, км'), this.mileage, '45 000', InputType.Number, 8, (value: string) => this.mileage = value)
        this.field(t('Госномер'), this.plate, '123 ABC 01', InputType.Normal, 32, (value: string) => this.plate = value)
        if (this.error !== '') {
          Text(this.error).fontSize(CAPTION_SIZE).fontColor($r('app.color.danger_text'))
        }
        AppButton({
          label: this.saving ? t('Сохраняем…') : t('Добавить в гараж'),
          loading: this.saving,
          ready: this.vin.length === VIN_LENGTH && this.make.trim() !== '' && this.model.trim() !== '' &&
            this.year.length === 4,
          action: () => this.save()
        }).margin({ top: GAP })
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
    }
    .backgroundColor($r('app.color.panel'))
  }
}
