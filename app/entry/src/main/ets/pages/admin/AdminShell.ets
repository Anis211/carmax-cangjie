import { signOut } from '../../core/ApiClient';
import { AppButton } from '../../components/AppButton';
import { BODY_SIZE, GAP, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';

@Component
export struct AdminShell {
  @Consume('nav') nav: NavPathStack;
  @StorageProp('userName') userName: string = '';

  build() {
    Column({ space: GAP }) {
      Text('Панель администратора').fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text(this.userName).fontSize(BODY_SIZE).fontColor($r('app.color.muted'))
      AppButton({ label: 'Командный центр ремонта', action: () => this.nav.pushPath({ name: 'Repair' }) })
      AppButton({ label: 'Выйти', secondary: true, action: () => signOut() })
    }
    .alignItems(HorizontalAlign.Start)
    .padding(PAGE_PADDING)
    .width('100%')
  }
}
