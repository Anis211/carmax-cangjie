import { t } from '../core/I18n';
import { DEFAULT_SERVER_URL } from '../core/ApiClient';
import { MOCK_CODE } from '../core/MockApi';
import { BODY_SIZE, CAPTION_SIZE, CONTROL_HEIGHT, CONTROL_RADIUS, GAP, PAGE_PADDING } from '../core/Theme';

@Component
export struct ServerSettings {
  @StorageLink('serverUrl') serverUrl: string = DEFAULT_SERVER_URL;
  @StorageLink('mockApi') mockApi: boolean = false;

  build() {
    NavDestination() {
      Column({ space: GAP }) {
        Text(t('Адрес сервера')).fontSize(CAPTION_SIZE).fontColor($r('app.color.muted')).width('100%')
        TextInput({ text: this.serverUrl, placeholder: DEFAULT_SERVER_URL })
          .type(InputType.URL)
          .height(CONTROL_HEIGHT)
          .borderRadius(CONTROL_RADIUS)
          .enabled(!this.mockApi)
          .onChange((value: string) => this.serverUrl = value.trim().replace(/\/+$/, ''))
        Row() {
          Text(t('MockApi без сервера')).fontSize(BODY_SIZE).fontColor($r('app.color.copy')).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.mockApi })
            .selectedColor($r('app.color.accent'))
            .onChange((isOn: boolean) => this.mockApi = isOn)
        }
        .width('100%')
        .height(CONTROL_HEIGHT)
        Text(t('В MockApi подходит код {0}. Номер 701 100 00 04 входит как администратор с любым ключом. ', MOCK_CODE) +
          t('Кабинет показывает записанные ответы демо-сервера.'))
          .fontSize(CAPTION_SIZE)
          .fontColor($r('app.color.muted'))
      }
      .padding(PAGE_PADDING)
    }
    .title(t('Настройки сервера'))
    .backgroundColor($r('app.color.ground'))
  }
}
