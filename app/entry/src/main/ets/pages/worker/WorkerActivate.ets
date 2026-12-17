import { t } from '../../core/I18n';
import { api, enter, VerifyResult } from '../../core/ApiClient';
import { errorText } from '../../core/AdminApi';
import { BODY_SIZE, CAPTION_SIZE, GAP, PAGE_PADDING } from '../../core/Theme';
import { errorLine } from '../../components/AdminKit';
import { AppButton } from '../../components/AppButton';

const PHONE_DIGITS = 10;
const CODE_LENGTH = 6;
const PASSWORD_MIN_LENGTH = 8;

interface ActivateBody {
  phone: string;
  code: string;
  newPassword: string;
}

@Component
export struct WorkerActivate {
  @State phone: string = '';
  @State code: string = '';
  @State password: string = '';
  @State busy: boolean = false;
  @State error: string = '';

  activate(): void {
    this.busy = true;
    const body: ActivateBody = { phone: `+7${this.phone}`, code: this.code, newPassword: this.password };
    api<VerifyResult>('POST', '/api/auth/worker-activate', body as Object as Record<string, Object>).then((result: VerifyResult) => {
      AppStorage.setOrCreate('token', result.token);
      enter('Worker', result.user);
    }).catch((e: Object) => {
      this.error = errorText(e);
    }).finally(() => {
      this.busy = false;
    });
  }

  build() {
    NavDestination() {
      Column({ space: GAP }) {
        Text(t('Администратор отправил вам код активации по SMS. Введите номер телефона и код.')).fontSize(BODY_SIZE)
          .fontColor($r('app.color.copy'))
        Row({ space: 8 }) {
          Text('+7').fontSize(BODY_SIZE).fontColor($r('app.color.muted'))
          TextInput({ placeholder: '7011234567', text: this.phone }).type(InputType.PhoneNumber).maxLength(PHONE_DIGITS)
            .layoutWeight(1).onChange((value: string) => {
              this.phone = value.replace(/\D/g, '');
            })
        }
        TextInput({ placeholder: t('Код из SMS'), text: this.code }).type(InputType.Number).maxLength(CODE_LENGTH)
          .onChange((value: string) => {
            this.code = value;
          })
        TextInput({ placeholder: t('Придумайте пароль, не короче {0} символов', PASSWORD_MIN_LENGTH), text: this.password })
          .type(InputType.NEW_PASSWORD).onChange((value: string) => {
            this.password = value;
          })
        errorLine(this.error)
        AppButton({ label: t('Активировать'), loading: this.busy,
          ready: this.phone.length === PHONE_DIGITS && this.code.length === CODE_LENGTH &&
            this.password.length >= PASSWORD_MIN_LENGTH, action: () => this.activate() })
        Text(t('Код действует несколько минут. Если он истёк, попросите администратора отправить новый.'))
          .fontSize(CAPTION_SIZE).fontColor($r('app.color.muted'))
      }
      .alignItems(HorizontalAlign.Start)
      .padding(PAGE_PADDING)
    }
    .title(t('Активация мастера'))
    .backgroundColor($r('app.color.ground'))
  }
}
