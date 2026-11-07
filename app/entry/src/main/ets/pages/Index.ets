import { api, enter, MeResult, setupStorage } from '../core/ApiClient';
import { SignIn } from './SignIn';
import { ServerSettings } from './ServerSettings';
import { Account } from './customer/Account';
import { AdminShell } from './admin/AdminShell';
import { CommandCenter } from './repair/CommandCenter';

setupStorage();

@Entry
@Component
struct Index {
  @Provide('nav') nav: NavPathStack = new NavPathStack();
  @StorageLink('home') home: string = '';

  aboutToAppear(): void {
    this.resume();
  }

  async resume(): Promise<void> {
    if ((AppStorage.get<string>('token') ?? '') === '') {
      this.home = 'SignIn';
      return;
    }
    try {
      const me = await api<MeResult>('GET', '/api/auth/me');
      if (me.user !== null) {
        enter(me.admin_elevated ? 'Admin' : 'Account', me.user);
        return;
      }
    } catch (e) {
    }
    this.home = 'SignIn';
  }

  @Builder
  destination(name: string) {
    if (name === 'ServerSettings') {
      ServerSettings()
    } else if (name === 'Repair') {
      CommandCenter()
    }
  }

  build() {
    Navigation(this.nav) {
      if (this.home === 'SignIn') {
        SignIn()
      } else if (this.home === 'Account') {
        Account()
      } else if (this.home === 'Admin') {
        AdminShell()
      } else {
        LoadingProgress().width(48).height(48).color($r('app.color.accent'))
      }
    }
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)
    .backgroundColor($r('app.color.ground'))
    .navDestination(this.destination)
  }
}
