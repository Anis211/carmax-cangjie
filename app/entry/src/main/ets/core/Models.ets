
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

export interface SessionPart {
  id: string;
  brand: string | null;
  name: string;
  quantity: number;
  price: number;
  status: string;
  price_status?: string;
}

export interface SessionWork {
  id: string;
  name: string;
  description: string;
  status: string;
  cost: number;
  cost_status: string;
  stage: string;
  parts: SessionPart[];
}

export interface SessionVehicle {
  make: string | null;
  model: string | null;
  license_plate: string | null;
}

export interface SessionProcess {
  total: number;
  completed: number;
  current_work_id: string | null;
  next_work_id: string | null;
}

export interface SessionTotals {
  repair: number;
  parts: number;
  total: number;
  pending_lines: number;
}

export interface SessionActivity {
  id: number;
  label: string;
  created_at: string;
}

export interface LiveSession {
  id: number;
  status: string;
  updated_at: string;
  vehicle: SessionVehicle;
  works: SessionWork[];
  unassigned_parts: SessionPart[];
  activity: SessionActivity[];
  process: SessionProcess;
  next_step: string;
  totals: SessionTotals;
}

export interface Overview {
  garage: Car[];
  archive: Car[];
  orders: PartOrder[];
  visits: Visit[];
  sessions: LiveSession[];
  pinned_car_id: number | null;
  priority: OverviewPriority | null;
  channels: string[];
  reference_garage?: ReferenceGarageCar[];
}

export function pinnedCar(overview: Overview): Car | null {
  return overview.garage.find((car: Car) => car.id === overview.pinned_car_id) ?? null;
}

export interface OverviewPriority {
  orders: PartOrder[];
  visits: Visit[];
  sessions: LiveSession[];
}

export interface Profile {
  id: number;
  name: string;
  phone: string | null;
  email: string | null;
  phone_verified: boolean;
  email_verified: boolean;
  city: string;
}

export interface ProfileResult {
  user: Profile;
  merged?: boolean;
}

export interface VehicleFocus {
  pinned_car_id: number | null;
}

export interface CarHistory {
  car: Car;
  visits: Visit[];
  orders: PartOrder[];
  imported: ImportedEntry[];
}

export interface ImportedEntry {
  id: number;
  kind: string;
  date: string | null;
  title: string;
  brand: string | null;
  quantity: number | null;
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

export interface NotificationPreferences {
  website: boolean;
  messengers: boolean;
  sms: boolean;
}

export interface NotificationList {
  items: AppNotification[];
  unread_count: number;
  preferences: NotificationPreferences;
}

export interface PreferencesResult {
  preferences: NotificationPreferences;
}

export interface LoyaltyTier {
  level: number;
  key: string;
  name: string;
  percent: number;
  purchases: number;
  spend: number | null;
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

export interface CatalogAttribute {
  key: string;
  name: string;
  value: string;
}

export interface CatalogCar {
  brand: string;
  name: string;
  attributes: CatalogAttribute[];
}

export interface CatalogNode {
  id: string;
  name: string;
  parentId: string;
  isLink: boolean;
}

export interface VehicleCatalog {
  car: CatalogCar;
  categories: CatalogNode[];
  groups: CatalogNode[];
}

export interface TreeNode {
  id: string;
  sourceId: string;
  name: string;
  parentId: string;
  isLink: boolean;
}

export interface CatalogUnit {
  id: string;
  name: string;
  imageUrl: string | null;
}

export interface UnitsResult {
  units: CatalogUnit[];
}

export interface ImagePosition {
  x1: number;
  x2: number;
  y1: number;
  y2: number;
  code: string;
}

export interface UnitPart {
  name: string;
  oemCode: string;
  nsiPartId: string;
  codeOnImage: string;
  imagePositions: ImagePosition[];
}

export interface UnitPartsResult {
  unit: CatalogUnit;
  parts: UnitPart[];
}

export interface CatalogPlace {
  vin: string;
  label: string;
  node: TreeNode | null;
  unit: CatalogUnit | null;
}

export interface PartQuery {
  guid: string;
  name: string;
  vin: string;
  label: string;
}

export interface OfferStock {
  key: string;
  city: string;
  delivery: string;
  deliveryAt: string;
  inventory: number | null;
  multiplicity: number;
  price: number;
  listPrice: number | null;
}

export interface CatalogOffer {
  key: string;
  guid: string;
  brand: string;
  name: string;
  isOriginal: boolean;
  inPreferredCity: boolean;
  stocks: OfferStock[];
}

export interface OfferProduct {
  guid: string;
  brand: string;
  name: string;
  category: string;
  isOriginal: boolean;
}

export interface PartOffersResult {
  product: OfferProduct;
  originals: CatalogOffer[];
  analogs: CatalogOffer[];
  locationMatched: boolean;
  discountPercent: number;
}

export interface CartAvailability {
  kind: string;
  inventory: number | null;
}

export interface CartVehicle {
  key: string;
  kind: string;
  label: string | null;
}

export interface CartItemView {
  id: number;
  name: string;
  brand: string;
  imageUrl: string | null;
  vehicle: CartVehicle;
  city: string;
  delivery: string | null;
  availability: CartAvailability;
  multiplicity: number;
  unitPrice: number;
  listPrice: number | null;
  quantity: number;
  lineTotal: number;
}

export interface CartGroup {
  key: string;
  kind: string;
  label: string | null;
  items: CartItemView[];
}

export interface CustomerCart {
  items: CartItemView[];
  groups: CartGroup[];
  itemCount: number;
  lineCount: number;
  total: number;
  deliveryNotice: string;
}

export interface CartReply {
  ok: boolean;
  applied: boolean;
  cart: CustomerCart;
}

export interface CheckoutOption {
  id: string;
  label: string;
}

export interface CheckoutPrompt {
  kind: string;
  nonce: string;
  checkoutId: number;
  text: string;
  options: CheckoutOption[];
}

export interface CheckoutReply {
  status: string;
  message?: string;
  checkoutId?: number;
  prompt?: CheckoutPrompt;
  orderId?: number;
  openCart?: boolean;
}

export interface VinCar {
  vin: string;
  make: string;
  year: number | null;
}

export interface VinLookup {
  car: VinCar;
}

export interface ChatMeta {
  role: string;
  createdAt: string;
}

export interface OfferArticle {
  article: string;
  kind: string;
}

export interface OfferChoice {
  index: number;
  kind: string;
  title: string;
  variantCount: number;
  hasOriginal: boolean;
  articles: OfferArticle[];
  price: string;
  city: string;
  timing: string;
  section: string;
  reply: string;
}

export interface OfferChoices {
  header: string;
  before: string;
  after: string;
  entries: OfferChoice[];
}

export interface ReplyChoice {
  label: string;
  reply: string;
}

export interface OfferNavRef {
  id: string;
  level: string;
}

export interface ChatEntry {
  text: string;
  metadata: ChatMeta;
  offerNav?: OfferNavRef;
  offerChoices?: OfferChoices;
  replyChoices?: ReplyChoice[];
}

export interface LiveTurn {
  stage: string;
  startedAt: number;
  updatedAt: number;
}

export interface ChatHistory {
  chat?: ChatEntry[];
  liveTurn?: LiveTurn;
}

export interface PromptOption {
  id: string;
  label: string;
  secondary?: boolean;
}

export interface MaxibotPrompt {
  kind: string;
  nonce: string;
  text?: string;
  options: PromptOption[];
}

export interface VehicleContext {
  kind: string;
  key: string;
  label: string;
}

export interface VehicleChoice {
  kind: string;
  carId: number | null;
  referenceGarageId: number | null;
}

export interface ReferenceGarageCar {
  id: number;
  make: string;
  model: string;
  year: number | null;
  engine: string;
}

export interface AutoContinue {
  reason: string;
  query: string;
}

export interface MaxibotAnswer {
  response?: string;
  offerNav?: OfferNavRef;
  offerChoices?: OfferChoices;
  replyChoices?: ReplyChoice[];
  prompt?: MaxibotPrompt;
  autoContinue?: AutoContinue;
  vehicleContext?: VehicleContext;
}

export interface PromptResult {
  status: string;
  message?: string;
  queryText?: string;
  vin?: string;
  prompt?: MaxibotPrompt;
  vehicleSearchToken?: string;
  selection?: VehicleChoice;
  vehicleContext?: VehicleContext;
}

export interface RowProductQuery {
  navId: string;
  level: string;
  n: number;
  guid: string;
  title: string;
}

export interface ProductVariant {
  offerIndex: number;
  brand: string;
  name: string;
  isOriginal: boolean;
  offerCount: number;
  cities: string[];
}

export interface RowProduct {
  kind: string;
  variant?: ProductVariant;
  variants?: ProductVariant[];
}

export interface ProductSpec {
  name: string;
  value: string;
}

export interface RelatedPart {
  guid: string;
  brand: string;
  article: string;
  name: string;
}

export interface RelatedGroup {
  bucket: string;
  title: string;
  parts: RelatedPart[];
}

export interface FitModel {
  name: string;
  from: string;
  to: string;
  engines: string[];
}

export interface FitMake {
  make: string;
  models: FitModel[];
}

export interface ProductSheet {
  guid: string;
  brand: string;
  article: string;
  name: string;
  category: string;
  isOriginal: boolean;
  photos: string[];
  photoStatus: string;
  characteristics: ProductSpec[];
  applicability: FitMake[];
  related: RelatedGroup[];
}

export interface ProductDetailsResult {
  product: ProductSheet;
  source: string;
}
