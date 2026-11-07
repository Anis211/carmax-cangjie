import { Car, LiveSession, SessionEvent } from '../../core/Models';
import { carTitle, formatDateTime } from '../../core/Format';
import { BODY_SIZE, CAPTION_SIZE, GAP, HEADING_SIZE, KICKER_SIZE, TITLE_SIZE } from '../../core/Theme';
import { Card } from '../../components/Card';
import { EmptyState } from '../../components/EmptyState';
import { StatusPill } from '../../components/StatusPill';

@Component
export struct SessionsTab {
  @Prop sessions: LiveSession[] = [];
  @Prop garage: Car[] = [];
  @Prop events: SessionEvent[] = [];

  activity(session: LiveSession): SessionEvent[] {
    return this.events.filter((event: SessionEvent) => event.session_id === session.id && event.label !== null)
      .reverse();
  }

  build() {
    Column({ space: GAP }) {
      Text('Ход работ в сервисе').fontSize(KICKER_SIZE).fontColor($r('app.color.accent_text'))
      Text('Ремонты в реальном времени').fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.copy'))
      Text('Изменения появляются здесь сразу после сохранения мастером.').fontSize(CAPTION_SIZE)
        .fontColor($r('app.color.muted'))
      if (this.sessions.length === 0) {
        EmptyState({ title: 'Сеансов ремонта пока нет',
          text: 'Когда мастер Carmax начнёт сеанс, его ход появится здесь в реальном времени.' })
      }
      ForEach(this.sessions, (session: LiveSession) => {
        Card() {
          Row() {
            Text(carTitle(this.garage.find((car: Car) => car.id === session.car_id)?.make ?? null,
              this.garage.find((car: Car) => car.id === session.car_id)?.model ?? null, 'Сеанс ремонта'))
              .fontSize(HEADING_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy')).layoutWeight(1)
            StatusPill({ status: session.status, label: session.status === 'active' ? 'В работе' : 'Завершён' })
          }
          .width('100%')
          Text('Ход ремонта').fontSize(KICKER_SIZE).fontColor($r('app.color.muted'))
          ForEach(this.activity(session), (event: SessionEvent) => {
            Row({ space: GAP }) {
              Text(event.label ?? '').fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
              Text(formatDateTime(event.created_at)).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
            }
            .width('100%')
          }, (event: SessionEvent) => `${event.id}`)
        }
      }, (session: LiveSession) => `${session.id}`)
    }
    .alignItems(HorizontalAlign.Start)
  }
}
