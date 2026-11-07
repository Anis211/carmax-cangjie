import { promptAction } from '@kit.ArkUI';
import { api, ApiError } from '../../core/ApiClient';
import { Car, Overview } from '../../core/Models';
import { formatDate } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, TITLE_SIZE } from '../../core/Theme';
import { AppButton } from '../../components/AppButton';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';

@Component
export struct GarageTab {
  @Consume('nav') nav: NavPathStack;
  @Prop overview: Overview;
  @State busy: number = 0;
  changed: () => void = () => {
  };
  addVehicle: () => void = () => {
  };

  async bind(car: Car, bound: boolean): Promise<void> {
    this.busy = car.id;
    try {
      await api<Object>('POST', `/api/account/vehicles/${car.id}/binding`, { 'bound': bound });
      promptAction.showToast({ message: bound ? 'Автомобиль снова в гараже' : 'Автомобиль перенесён в архив' });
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
      Text([car.license_plate ?? '', car.mileage !== null ? `${car.mileage.toLocaleString('ru-RU')} км` : '']
        .filter((part: string) => part !== '').join(' · ')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
    }
  }

  build() {
    Column({ space: GAP }) {
      Text('Мои автомобили').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text('Гараж').fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text('Сохраните автомобили один раз, чтобы быстрее находить совместимые запчасти.')
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      AppButton({ label: 'Добавить автомобиль', action: this.addVehicle })
      if (this.overview.garage.length === 0) {
        EmptyState({ title: 'Ваш гараж готов',
          text: 'Добавьте автомобиль, чтобы сохранить VIN и точнее подбирать совместимые запчасти.' })
      }
      ForEach(this.overview.garage, (car: Car) => {
        Card() {
          Text(`${car.make} ${car.model}`).fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.copy'))
          this.facts(car)
          Row({ space: GAP }) {
            AppButton({ label: 'История', secondary: true,
              action: () => this.nav.pushPath({ name: 'CarPage', param: car.id }) }).layoutWeight(1)
            AppButton({ label: 'Ресурс запчастей', secondary: true,
              action: () => this.nav.pushPath({ name: 'CarParts', param: car.id }) }).layoutWeight(1)
          }
          AppButton({ label: 'Убрать в архив', secondary: true, loading: this.busy === car.id,
            action: () => this.bind(car, false) })
        }
      }, (car: Car) => `${car.id}`)
      if (this.overview.archive.length > 0) {
        Text('Архив').fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
        Text('Отвязанные автомобили. История покупок и обслуживания сохранена.')
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
        ForEach(this.overview.archive, (car: Car) => {
          Card() {
            Text(`${car.make} ${car.model}`).fontSize(BODY_SIZE).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.copy'))
            Text(`Отвязан ${formatDate(car.unbound_at)}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            Row({ space: GAP }) {
              AppButton({ label: 'История', secondary: true,
                action: () => this.nav.pushPath({ name: 'CarPage', param: car.id }) }).layoutWeight(1)
              AppButton({ label: 'Привязать обратно', secondary: true, loading: this.busy === car.id,
                action: () => this.bind(car, true) }).layoutWeight(1)
            }
          }
        }, (car: Car) => `${car.id}`)
      }
    }
    .alignItems(HorizontalAlign.Start)
  }
}
