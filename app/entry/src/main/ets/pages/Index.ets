import { ConfigurationConstant } from '@kit.AbilityKit';
import { api, enter, MeResult, setupStorage } from '../core/ApiClient';
import { CatalogPlace, PartOrder, PartQuery, RowProductQuery } from '../core/Models';
import { SignIn } from './SignIn';
import { ServerSettings } from './ServerSettings';
import { Landing } from './Landing';
import { Account } from './customer/Account';
import { CarPage } from './customer/CarPage';
import { CarParts } from './customer/CarParts';
import { OrderDetails } from './customer/OrderDetails';
import { Catalog, CatalogUnitPage, CatalogUnits } from './customer/Catalog';
import { PartPage } from './customer/PartPage';
import { Vin } from './customer/Vin';
import { Order } from './customer/Order';
import { Maxibot } from './customer/Maxibot';
import { MaxibotProduct } from './customer/MaxibotProduct';
import { TelegramHistory } from './customer/TelegramHistory';
import { StoryPlayer } from './customer/StoryPlayer';
import { StoryStart } from '../components/HomeShowcase';
import { AdminShell } from './admin/AdminShell';
import { AdminDashboard } from './admin/AdminDashboard';
import { AdminDay } from './admin/AdminDay';
import { AdminOrder, AdminOrders } from './admin/AdminOrders';
import { AdminPurchase } from './admin/AdminPurchase';
import { AdminRepairs } from './admin/AdminRepairs';
import { AdminBalances, AdminCustomer } from './admin/AdminBalances';
import { AdminAddCustomer, AdminAddVehicle, AdminCrm } from './admin/AdminCrm';
import { AdminAddWorker, AdminWorker, AdminWorkers } from './admin/AdminWorkers';
import { AdminMedia } from './admin/AdminMedia';
import { AdminShopSettings } from './admin/AdminShopSettings';
import { AdminReference, AdminStock, AdminSupplierStock, AdminVinHistory } from './admin/AdminLibrary';
import { WorkerRow } from '../core/AdminModels';
import { CommandCenter } from './repair/CommandCenter';
import { RepairSession } from './repair/RepairSession';
import { BookingDetailPage } from './repair/BookingsPanel';
import { PartsRequestPage, PartsRequests } from './admin/PartsRequests';
import { OrderSelection } from './admin/OrderSelection';
import { WorkerHome, WorkerRepair } from './worker/WorkerHome';
import { WorkerActivate } from './worker/WorkerActivate';

setupStorage();

@Entry
@Component
struct Index {
  @Provide('nav') nav: NavPathStack = new NavPathStack();
  @StorageLink('home') @Watch('homeChanged') home: string = '';
  @StorageProp('colorMode') colorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;

  aboutToAppear(): void {
    getContext(this).getApplicationContext().setColorMode(this.colorMode);
    this.resume();
  }

  homeChanged(): void {
    this.nav.clear(false);
  }

  async resume(): Promise<void> {
    if ((AppStorage.get<string>('token') ?? '') !== '') {
      try {
        const me = await api<MeResult>('GET', '/api/auth/me');
        if (me.user !== null) {
          enter(me.admin_elevated ? 'Admin' : me.role === 'worker' ? 'Worker' : 'Account', me.user);
          return;
        }
      } catch (e) {
      }
    }
    this.home = 'Landing';
  }

  @Builder
  destination(name: string, param: Object) {
    if (name === 'SignIn') {
      SignIn()
    } else if (name === 'ServerSettings') {
      ServerSettings()
    } else if (name === 'CarPage') {
      CarPage({ carId: param as number })
    } else if (name === 'CarParts') {
      CarParts({ carId: param as number })
    } else if (name === 'OrderDetails') {
      OrderDetails({ order: param as PartOrder })
    } else if (name === 'Catalog') {
      Catalog({ vin: typeof param === 'string' ? param as string : '' })
    } else if (name === 'CatalogUnits') {
      CatalogUnits({ place: param as CatalogPlace })
    } else if (name === 'CatalogUnit') {
      CatalogUnitPage({ place: param as CatalogPlace })
    } else if (name === 'PartPage') {
      PartPage({ query: param as PartQuery })
    } else if (name === 'Vin') {
      Vin()
    } else if (name === 'Order') {
      Order()
    } else if (name === 'Maxibot') {
      Maxibot({ opening: typeof param === 'string' ? param as string : '' })
    } else if (name === 'MaxibotProduct') {
      MaxibotProduct({ query: param as RowProductQuery })
    } else if (name === 'TelegramHistory') {
      TelegramHistory()
    } else if (name === 'StoryPlayer') {
      StoryPlayer({ start: param as StoryStart })
    } else if (name === 'Repair') {
      CommandCenter()
    } else if (name === 'RepairSession') {
      RepairSession({ sessionId: param as number })
    } else if (name === 'BookingDetail') {
      BookingDetailPage({ bookingId: param as number })
    } else if (name === 'PartsRequests') {
      PartsRequests()
    } else if (name === 'PartsRequest') {
      PartsRequestPage({ requestId: param as number })
    } else if (name === 'OrderSelection') {
      OrderSelection({ orderId: param as number })
    } else if (name === 'WorkerRepair') {
      WorkerRepair({ sessionId: param as number })
    } else if (name === 'WorkerActivate') {
      WorkerActivate()
    } else if (name === 'AdminDashboard') {
      AdminDashboard()
    } else if (name === 'AdminDay') {
      AdminDay()
    } else if (name === 'AdminOrders') {
      AdminOrders()
    } else if (name === 'AdminOrder') {
      AdminOrder({ orderId: param as number })
    } else if (name === 'AdminPurchase') {
      AdminPurchase()
    } else if (name === 'AdminRepairs') {
      AdminRepairs()
    } else if (name === 'AdminBalances') {
      AdminBalances()
    } else if (name === 'AdminCustomer') {
      AdminCustomer({ customerId: param as number })
    } else if (name === 'AdminCrm') {
      AdminCrm()
    } else if (name === 'AdminAddCustomer') {
      AdminAddCustomer()
    } else if (name === 'AdminAddVehicle') {
      AdminAddVehicle({ customerId: param as number })
    } else if (name === 'AdminWorkers') {
      AdminWorkers()
    } else if (name === 'AdminWorker') {
      AdminWorker({ worker: param as WorkerRow })
    } else if (name === 'AdminAddWorker') {
      AdminAddWorker()
    } else if (name === 'AdminShopSettings') {
      AdminShopSettings()
    } else if (name === 'AdminMedia') {
      AdminMedia()
    } else if (name === 'AdminReference') {
      AdminReference()
    } else if (name === 'AdminStock') {
      AdminStock()
    } else if (name === 'AdminSupplierStock') {
      AdminSupplierStock()
    } else if (name === 'AdminVinHistory') {
      AdminVinHistory()
    }
  }

  build() {
    Navigation(this.nav) {
      if (this.home === 'Landing') {
        Landing()
      } else if (this.home === 'Account') {
        Account()
      } else if (this.home === 'Guest') {
        Account({ guest: true })
      } else if (this.home === 'Admin') {
        AdminShell()
      } else if (this.home === 'Worker') {
        WorkerHome()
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
