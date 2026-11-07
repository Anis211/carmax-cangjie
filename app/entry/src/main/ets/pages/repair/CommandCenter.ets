import { BODY_SIZE, PAGE_PADDING } from '../../core/Theme';

@Component
export struct CommandCenter {
  build() {
    NavDestination() {
      Text('Записи и живые сессии появятся здесь.')
        .fontSize(BODY_SIZE)
        .fontColor($r('app.color.muted'))
        .padding(PAGE_PADDING)
    }
    .title('Командный центр ремонта')
    .backgroundColor($r('app.color.ground'))
  }
}
