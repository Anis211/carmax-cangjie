export const MAX_QUANTITY = 99;

export interface Car {
  id: number;
  vin: string;
  make: string;
  model: string;
  year: number;
  mileage: number | null;
  license_plate: string | null;
  unbound_at: string | null;
}

export interface OrderItem {
  id: number;
  name: string;
  brand: string;
  article: string;
  quantity: number;
  price: number;
  status: string;
  arrival_date: string | null;
  delivery_label: string | null;
  paid: boolean;
}

export interface PartOrder {
  id: number;
  order_id: string;
  purchase_date: string | null;
  total: number;
  active: boolean;
  discount_percent: number;
  reference_total: number | null;
  discount_saved: number;
  items: OrderItem[];
}

export interface RepairPart {
  id: number;
  name: string;
  quantity: number;
  status: string;
  total_price: number;
  price_status: string;
  arrival_date: string | null;
}

export interface RepairWork {
  id: number;
  service_type: string;
  description: string | null;
  status: string;
  cost: number;
  cost_status: string;
  parts: RepairPart[];
}

export interface Visit {
  id: number;
  date: string;
  start_time: string | null;
  status: string;
  cost: number;
  list_cost: number | null;
  discount_percent: number;
  discount_saved: number;
  client_car_make: string | null;
  client_car_model: string | null;
  client_car_vin: string | null;
  works: RepairWork[];
}

export interface LiveSession {
  id: number;
  car_id: number | null;
  status: string;
}

export interface Overview {
  garage: Car[];
  archive: Car[];
  orders: PartOrder[];
  visits: Visit[];
  sessions: LiveSession[];
}

export interface CarHistory {
  car: Car;
  visits: Visit[];
  orders: PartOrder[];
}

export interface LifespanEstimate {
  ok: boolean;
  min_km: number | null;
  max_km: number | null;
  months_min: number;
  months_max: number;
  overview: string;
  state: string;
  label: string;
  position: number;
  window_start: number;
}

export interface LifespanEntry {
  part_id: number;
  estimate: LifespanEstimate;
}

export interface LifespanResult {
  estimates: LifespanEntry[];
}

export interface AppNotification {
  id: number;
  title: string;
  body: string;
  tab: string | null;
  read_at: string | null;
  created_at: string;
}

export interface NotificationList {
  items: AppNotification[];
  unread_count: number;
}

export interface LoyaltyTier {
  level: number;
  key: string;
  name: string;
  percent: number;
}

export interface LoyaltyCard {
  level: number;
  name: string;
  percent: number;
  has_card: boolean;
  next_step: string;
}

export interface LoyaltyStanding {
  purchases: number;
  visits: number;
  spent: number;
}

export interface DiscountCardResult {
  card: LoyaltyCard;
  standing: LoyaltyStanding;
  tiers: LoyaltyTier[];
}

export interface SessionEvent {
  id: number;
  session_id: number;
  label: string | null;
  created_at: string;
}

export interface EventPage {
  events: SessionEvent[];
  last_id: number;
  unread_notifications: number;
}

export interface CatalogPart {
  id: number;
  category: string;
  unit: string;
  name: string;
  brand: string;
  article: string;
  price: number;
  description: string;
}

export interface CatalogUnit {
  name: string;
  parts: CatalogPart[];
}

export interface CatalogCategory {
  name: string;
  units: CatalogUnit[];
}

export interface CatalogResult {
  categories: CatalogCategory[];
}

export interface CartLine {
  part: CatalogPart;
  quantity: number;
}

export interface PlacedOrder {
  order_id: string;
  total: number;
}

export interface VinCar {
  vin: string;
  make: string;
  year: number | null;
}

export interface VinLookup {
  car: VinCar;
}
