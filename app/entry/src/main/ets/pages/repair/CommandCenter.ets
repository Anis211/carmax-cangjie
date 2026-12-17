import { t } from '../../core/I18n';
import { PAGE_PADDING } from '../../core/Theme';
import { ChipOption, ChipRow } from '../../components/AdminKit';
import { SessionsPanel } from './SessionsPanel';
import { BookingsPanel, OrdersPanel } from './BookingsPanel';
import { OperationsPanel } from './OperationsPanel';
import { AssistantPanel } from './AssistantPanel';

const PANELS: ChipOption[] = [
  { id: 'sessions', label: t('Визиты') }, { id: 'assistant', label: t('Ассистент') }, { id: 'bookings', label: t('Записи') },
  { id: 'orders', label: t('Заказы') }, { id: 'operations', label: t('Сводка') }
];

@Component
export struct CommandCenter {
  @State panel: string = 'sessions';

  build() {
    NavDestination() {
      Column() {
        Row() {
          ChipRow({ options: PANELS, selected: this.panel, onSelect: (id: string) => {
            this.panel = id;
          } })
        }
        .padding({ left: PAGE_PADDING, right: PAGE_PADDING, top: 8, bottom: 8 })
        if (this.panel === 'sessions') {
          SessionsPanel().layoutWeight(1)
        } else if (this.panel === 'assistant') {
          AssistantPanel().layoutWeight(1)
        } else if (this.panel === 'bookings') {
          BookingsPanel().layoutWeight(1)
        } else if (this.panel === 'orders') {
          OrdersPanel().layoutWeight(1)
        } else {
          OperationsPanel().layoutWeight(1)
        }
      }
      .height('100%')
    }
    .title(t('Командный центр ремонта'))
    .backgroundColor($r('app.color.ground'))
  }
}
