import { RepairWork, Visit } from '../../core/Models';
import { carTitle, formatDate, formatMoney } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, KICKER_SIZE, TITLE_SIZE } from '../../core/Theme';
import { Card } from '../../components/Card';
import { DiscountLine } from '../../components/DiscountLine';
import { EmptyState } from '../../components/EmptyState';
import { StatusPill } from '../../components/StatusPill';

@Component
export struct VisitsTab {
  @Prop visits: Visit[] = [];

  build() {
    Column({ space: GAP }) {
      Text('Записи').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text(`Визиты · ${this.visits.length}`).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      Text('Все записи, оформленные на сайте или в чате Maxibot, вместе с согласованными работами.')
        .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      if (this.visits.length === 0) {
        EmptyState({ title: 'Запланированных визитов пока нет',
          text: 'Попросите Maxibot записать вас на ремонт — запись и согласованные работы появятся здесь.' })
      }
      ForEach(this.visits, (visit: Visit) => {
        Card() {
          Row() {
            Text(`${formatDate(visit.date)}${visit.start_time !== null ? ` · ${visit.start_time}` : ''}`)
              .fontSize(BODY_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy')).layoutWeight(1)
            StatusPill({ status: visit.status })
          }
          .width('100%')
          Text(`${carTitle(visit.client_car_make, visit.client_car_model, visit.client_car_vin ?? 'Не указано')} · ` +
            `Итого ${formatMoney(visit.cost)}`).fontSize(CAPTION_SIZE).fontColor($r('app.color.copy_soft'))
          if (visit.list_cost !== null) {
            DiscountLine({ listTotal: visit.list_cost, label: `Скидка по карте (${visit.discount_percent}%)`,
              saved: visit.discount_saved })
          }
          ForEach(visit.works, (work: RepairWork) => {
            Row({ space: GAP }) {
              Column({ space: 2 }) {
                Text(work.service_type).fontSize(BODY_SIZE).fontColor($r('app.color.copy'))
                Text(work.description ?? '').fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text(work.cost_status === 'pending' ? 'Цена уточняется' : formatMoney(work.cost))
                .fontSize(CAPTION_SIZE).fontColor($r('app.color.copy'))
            }
            .width('100%')
          }, (work: RepairWork) => `${work.id}`)
        }
      }, (visit: Visit) => `${visit.id}`)
    }
    .alignItems(HorizontalAlign.Start)
  }
}
