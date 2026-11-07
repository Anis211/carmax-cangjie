import { signOut } from '../../core/ApiClient';
import { AppButton } from '../../components/AppButton';
import { BODY_SIZE, GAP, PAGE_PADDING, TITLE_SIZE } from '../../core/Theme';

@Component
export struct Account {
  @StorageProp('userName') userName: string = '';

  build() {
    Column({ space: GAP }) {
      Text(`Здравствуйте, ${this.userName}`).fontSize(TITLE_SIZE).fontWeight(FontWeight.Bold).fontColor($r('app.color.copy'))
      Text('Личный кабинет Carmax').fontSize(BODY_SIZE).fontColor($r('app.color.muted'))
      AppButton({ label: 'Выйти', secondary: true, action: () => signOut() })
    }
    .alignItems(HorizontalAlign.Start)
    .padding(PAGE_PADDING)
    .width('100%')
  }
}
