import { t } from '../../core/I18n';
import { promptAction } from '@kit.ArkUI';
import { api, ApiError } from '../../core/ApiClient';
import { Car, Overview, pinnedCar } from '../../core/Models';
import { formatDate } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';
import { StatusPill } from '../../components/StatusPill';

const CHIP_HEIGHT = 36;

@Component
export struct GarageTab {
  @Consume('nav') nav: NavPathStack;
  @Prop overview: Overview;
  @State busy: number = 0;
  changed: () => void = () => {
  };
  addVehicle: () => void = () => {
  };
  focus: (carId: number | null) => void = () => {
  };

  @Builder
  chip(label: string, active: boolean, carId: number | null) {
    Text(label)
      .height(CHIP_HEIGHT)
      .padding({ left: 14, right: 14 })
      .borderRadius(CHIP_HEIGHT / 2)
      .fontSize(CAPTION_SIZE)
      .fontColor(active ? $r('app.color.accent_text') : $r('app.color.copy'))
      .backgroundColor(active ? $r('app.color.accent_wash') : $r('app.color.panel'))
      .border({ width: 1, color: active ? $r('app.color.accent') : $r('app.color.line') })
      .accessibilityText(active ? t('{0}, выбрано', label) : label)
      .onClick(() => {
        if (!active) {
          this.focus(carId);
        }
      })
  }

  @Builder
  focusSelector() {
    Scroll() {
      Row({ space: 8 }) {
        this.chip(t('Все автомобили'), pinnedCar(this.overview) === null, null)
        ForEach(this.overview.garage, (car: Car) => {
          this.chip(`${car.make} ${car.model}`, car.id === this.overview.pinned_car_id, car.id)
        }, (car: Car) => `${car.id}`)
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    Text(pinnedCar(this.overview) === null ? t('Заказы, записи и подбор запчастей показаны по всем автомобилям.') :
      t('Заказы, записи и подбор запчастей показаны только для {0} {1}.', pinnedCar(this.overview)?.make, pinnedCar(this.overview)?.model))
      .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
  }

  async bind(car: Car, bound: boolean): Promise<void> {
    this.busy = car.id;
    try {
      await api<Object>('POST', `/api/account/vehicles/${car.id}/binding`, { 'bound': bound });
      promptAction.showToast({ message: bound ? t('Автомобиль снова в гараже') : t('Автомобиль перенесён в архив') });
      this.changed();
    } catch (e) {
      promptAction.showToast({ message: (e as ApiError).message });
    } finally {
      this.busy = 0;
    }
  }

  @Builder
  facts(car: Car) {
    Text(`${car.year} · VIN ${car.vin}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    if (car.license_plate !== null || car.mileage !== null) {
      Text([car.license_plate ?? '', car.mileage !== null ? t('{0} км', car.mileage.toLocaleString('ru-RU')) : '']
        .filter((part: string) => part !== '').join(' · ')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    }
  }

  build() {
    Column({ space: GAP }) {
      Text(t('Мои автомобили')).fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(t('Гараж')).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text(t('Сохраните автомобили один раз, чтобы быстрее находить совместимые запчасти.'))
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      AppButton({ label: t('Добавить автомобиль'), action: this.addVehicle })
      if (this.overview.garage.length === 0) {
        EmptyState({ title: t('Ваш гараж готов'),
          text: t('Добавьте автомобиль, чтобы сохранить VIN и точнее подбирать совместимые запчасти.') })
      } else {
        this.focusSelector()
      }
      ForEach(this.overview.garage, (car: Car) => {
        Card() {
          Row() {
            Text(`${car.make} ${car.model}`).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.copy')).layoutWeight(1)
            if (car.id === this.overview.pinned_car_id) {
              StatusPill({ status: 'completed', label: t('Выбран') })
            }
          }
          .width('100%')
          this.facts(car)
          Row({ space: GAP }) {
            AppButton({ label: t('История'), secondary: true,
              action: () => this.nav.pushPath({ name: 'CarPage', param: car.id }) }).layoutWeight(1)
            AppButton({ label: t('Ресурс запчастей'), secondary: true,
              action: () => this.nav.pushPath({ name: 'CarParts', param: car.id }) }).layoutWeight(1)
          }
          AppButton({ label: t('Убрать в архив'), secondary: true, loading: this.busy === car.id,
            action: () => this.bind(car, false) })
        }
      }, (car: Car) => `${car.id}`)
      if (this.overview.archive.length > 0) {
        Text(t('Архив')).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        Text(t('Отвязанные автомобили. История покупок и обслуживания сохранена.'))
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        ForEach(this.overview.archive, (car: Car) => {
          Card() {
            Text(`${car.make} ${car.model}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.copy'))
            Text(t('Отвязан {0}', formatDate(car.unbound_at))).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            Row({ space: GAP }) {
              AppButton({ label: t('История'), secondary: true,
                action: () => this.nav.pushPath({ name: 'CarPage', param: car.id }) }).layoutWeight(1)
              AppButton({ label: t('Привязать обратно'), secondary: true, loading: this.busy === car.id,
                action: () => this.bind(car, true) }).layoutWeight(1)
            }
          }
        }, (car: Car) => `${car.id}`)
      }
    }
    .alignItems(HorizontalAlign.Start)
  }
}
