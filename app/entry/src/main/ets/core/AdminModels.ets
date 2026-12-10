export interface Balance {
  total: number;
  paid: number;
  outstanding: number;
  incompleteDocuments: number;
}

export interface VehicleRef {
  label: string | null;
  plate: string | null;
  vin: string | null;
}

export interface CustomerRow {
  id: number;
  name: string;
  phone: string | null;
  account: boolean;
  manual: boolean;
  vehicles: VehicleRef[];
  vehicleCount: number;
  orders: number;
  activeOrders: number;
  repairs: number;
  repairsInWork: number;
  documents: number;
  lastActivity: string | null;
  balance: Balance;
  unpaidCount: number;
  oldestUnpaidAt: string | null;
}

export interface CrmSummary {
  total: number;
  withActiveOrders: number;
  withRepairInWork: number;
  withDebt: number;
  outstanding: number;
}

export interface DebtCounts {
  all: number;
  with: number;
  without: number;
}

export interface CustomerPage {
  customers: CustomerRow[];
  total: number;
  offset: number;
  limit: number;
  summary: CrmSummary | null;
  counts: DebtCounts | null;
}

export interface OrderLineDestination {
  kind: string;
  label: string;
}

export interface DocumentLine {
  id: number;
  name: string;
  brand: string;
  article: string;
  quantity: number;
  price: number;
  total: number;
  status: string;
  paid: boolean;
  paymentMethod: string | null;
  handedOverAt: string | null;
  installedAt: string | null;
  supplier: string;
  destination: OrderLineDestination | null;
}

export interface DocumentBalance {
  total: number;
  paid: number;
  outstanding: number;
  complete: boolean;
  pendingLines: number;
}

export interface CustomerOrder {
  id: number;
  ref: string;
  at: string | null;
  reservationId: number | null;
  countedIn: string;
  balance: DocumentBalance;
  handover: string;
  completedAt: string | null;
  lines: DocumentLine[];
}

export interface VisitWorkItem {
  id: number;
  name: string;
  quantity: number;
  total: number;
  priceStatus: string;
}

export interface VisitWork {
  id: number;
  workId: string;
  name: string;
  status: string;
  cost: number;
  costStatus: string;
  paymentMethod: string | null;
  items: VisitWorkItem[];
}

export interface VisitPart {
  id: number;
  orderId: number;
  name: string;
  quantity: number;
  total: number;
  status: string;
  paid: boolean;
}

export interface CustomerVisit {
  id: number;
  ref: string;
  at: string | null;
  status: string;
  vehicle: VehicleRef;
  balance: DocumentBalance;
  works: VisitWork[];
  parts: VisitPart[];
}

export interface UnpaidDocument {
  key: string;
  kind: string;
  id: number;
  ref: string;
  at: string | null;
  total: number;
  paid: number;
  outstanding: number;
}

export interface PaymentAllocation {
  kind: string;
  id: number;
  ref: string;
  amount: number;
}

export interface LedgerPayment {
  id: number;
  amount: number;
  method: string;
  paidAt: string;
  comment: string | null;
  recordedBy: string;
  allocations: PaymentAllocation[];
}

export interface HistoryEvent {
  id: string;
  at: string | null;
  kind: string;
  title: string;
  detail: string;
  amount: number | null;
  tone: string | null;
}

export interface CustomerVehicle {
  carId: number | null;
  vin: string;
  label: string | null;
  plate: string | null;
  unbound: boolean;
  make: string | null;
  model: string | null;
  year: number | null;
  notes: string | null;
}

export interface CustomerDetail {
  id: number;
  name: string;
  phone: string | null;
  email: string | null;
  manual: boolean;
  notes: string | null;
  since: string;
  vehicles: CustomerVehicle[];
  orders: CustomerOrder[];
  visits: CustomerVisit[];
  unpaid: UnpaidDocument[];
  payments: LedgerPayment[];
  balance: Balance;
  history: HistoryEvent[];
}

export interface CustomerDetailResult {
  customer: CustomerDetail;
}

export interface Conflict {
  kind: string;
  blocking: boolean;
  vin: string | null;
  customer: ConflictCustomer;
}

export interface ConflictCustomer {
  id: number;
  name: string | null;
  phone: string | null;
}

export interface ConflictResult {
  conflicts: Conflict[];
}

export interface LineFlags {
  overdue: boolean;
  blocking: boolean;
}

export interface LinePart {
  name: string;
  brand: string;
  article: string;
  oemNumber: string | null;
}

export interface LineCustomer {
  id: number;
  name: string;
  phone: string | null;
}

export interface ProcurementLine {
  id: number;
  orderId: number;
  orderRef: string;
  orderedAt: string | null;
  part: LinePart;
  quantity: number;
  unitPrice: number;
  total: number;
  unitCost: number | null;
  supplier: string;
  warehouse: string | null;
  status: string;
  eta: string | null;
  flags: LineFlags;
  paid: boolean;
  handedOverAt: string | null;
  installedAt: string | null;
  customer: LineCustomer;
  matched: boolean;
}

export interface OrderTotals {
  total: number;
  cost: number;
  costUnknownLines: number;
}

export interface OrderGroupRepair {
  id: number;
  status: string;
  box: number | null;
}

export interface OrderGroup {
  id: number;
  ref: string;
  createdAt: string | null;
  origin: string;
  customer: LineCustomer;
  repair: OrderGroupRepair | null;
  suppliers: string[];
  state: string;
  breakdown: string;
  payment: string;
  balance: DocumentBalance | null;
  handover: string;
  flags: LineFlags;
  totals: OrderTotals;
  lines: ProcurementLine[];
}

export interface OrderCounts {
  all: number;
  pending: number;
  ordered: number;
  in_transit: number;
  partial: number;
  received: number;
  overdue: number;
  blocking: number;
}

export interface OrderSummary {
  groups: number;
  lines: number;
  value: number;
  cost: number;
  inTransit: number;
  pendingLines: number;
}

export interface OrderPage {
  groups: OrderGroup[];
  total: number;
  counts: OrderCounts;
  summary: OrderSummary;
}

export interface OrderGroupResult {
  group: OrderGroup;
}

export interface FulfilmentResult {
  duplicate: boolean;
  completed: boolean | null;
}

export interface BoardWorker {
  id: number;
  name: string;
}

export interface BoardWork {
  id: number;
  name: string;
  status: string;
  cost: number;
  costStatus: string;
}

export interface BoardPart {
  id: number;
  name: string;
  status: string;
  eta: string | null;
  flags: LineFlags;
}

export interface BoardCustomer {
  id: number | null;
  name: string | null;
  phone: string | null;
}

export interface BoardCard {
  id: string;
  kind: string;
  ref: string;
  reservationId: number | null;
  sessionId: number | null;
  sessionStatus: string | null;
  column: string;
  reason: string;
  status: string;
  box: number | null;
  worker: BoardWorker | null;
  crew: BoardWorker[];
  customer: BoardCustomer;
  vehicle: VehicleRef;
  startedAt: string | null;
  dueAt: string | null;
  overdueIntake: boolean;
  works: BoardWork[];
  parts: BoardPart[];
  waitingParts: number;
}

export interface BoardColumn {
  id: string;
  title: string;
  hint: string;
}

export interface WorkerLoad {
  id: number;
  name: string;
  speciality: string;
  archived: boolean;
  activeRepairs: number;
  worksInProgress: number;
}

export interface BoardBay {
  number: number;
  name: string;
  cardId: string | null;
  conflict: boolean;
}

export interface RepairBoard {
  columns: BoardColumn[];
  cards: BoardCard[];
  workers: WorkerLoad[];
  bays: BoardBay[];
  staleScheduled: number;
}

export interface AttentionAction {
  label: string;
  view: string;
}

export interface AttentionItem {
  id: string;
  tone: string;
  title: string;
  detail: string;
  action: AttentionAction;
}

export interface MetricCount {
  count: number;
}

export interface InRepairMetric {
  count: number;
  bays: number;
  bayTotal: number;
}

export interface AwaitingMetric {
  count: number;
  overdueLines: number;
}

export interface TransitMetric {
  lines: number;
  ordered: number;
  requested: number;
  value: number;
}

export interface ReadyMetric {
  count: number;
  endedToday: number;
}

export interface RevenueMetric {
  total: number;
  parts: number;
  labour: number;
  estimatedLabour: number;
}

export interface ReceivableMetric {
  outstanding: number;
  customers: number;
}

export interface DashboardMetrics {
  inRepair: InRepairMetric;
  awaitingParts: AwaitingMetric;
  inTransit: TransitMetric;
  ready: ReadyMetric;
  revenueToday: RevenueMetric;
  receivable: ReceivableMetric;
}

export interface SupplierSession {
  state: string;
  expiresAt: string | null;
}

export interface SupplierStatus {
  code: string;
  linesToday: number;
  session: SupplierSession;
}

export interface Dashboard {
  metrics: DashboardMetrics;
  attention: AttentionItem[];
  workers: WorkerLoad[];
  arriving: ProcurementLine[];
  suppliers: SupplierStatus[];
  staleScheduled: number;
}

export interface DayLine {
  kind: string;
  id: string;
  source: string | null;
  name: string;
  quantity: number;
  unitPrice: number | null;
  status: string;
}

export interface DayMethod {
  method: string;
  label: string;
  amount: number;
}

export interface DayMoney {
  total: number;
  paid: number;
  outstanding: number;
  stateLabel: string;
  state: string;
  methods: DayMethod[];
}

export interface DayCustomer {
  name: string | null;
  phone: string | null;
}

export interface DayCard {
  key: string;
  kind: string;
  ref: string;
  stage: string;
  at: string | null;
  vehicle: VehicleRef;
  customer: DayCustomer;
  workers: string[];
  lines: DayLine[];
  money: DayMoney | null;
}

export interface DayTotals {
  cards: number;
  repairs: number;
  orders: number;
  total: number;
  paid: number;
  outstanding: number;
  methods: DayMethod[];
}

export interface DayOverview {
  date: string;
  cards: DayCard[];
  totals: DayTotals;
}

export interface DayResult {
  day: DayOverview;
  today: string;
}

export interface WorkerCurrent {
  title: string;
  status: string;
}

export interface WorkerRow {
  id: number;
  name: string;
  phone: string | null;
  email: string | null;
  speciality: string | null;
  notes: string | null;
  archivedAt: string | null;
  iinMasked: string | null;
  accountStatus: string;
  current: WorkerCurrent | null;
  openWorks: number;
  inProgress: number;
  completedThisMonth: number;
  accruedThisMonth: number;
  totalEarned: number;
  totalPaid: number;
}

export interface WorkerSummary {
  active: number;
  archived: number;
  inProgress: number;
  completedThisMonth: number;
  accruedThisMonth: number;
}

export interface WorkerList {
  workers: WorkerRow[];
  summary: WorkerSummary;
}

export interface JournalRepair {
  ref: string;
}

export interface JournalItem {
  id: string;
  entryId: number | null;
  kind: string;
  startTime: string | null;
  endTime: string | null;
  durationMinutes: number | null;
  repair: JournalRepair | null;
  work: string;
  status: string;
  notes: string | null;
  accrual: number | null;
  voided: boolean;
  editable: boolean;
}

export interface JournalDay {
  date: string;
  items: JournalItem[];
}

export interface JournalSummary {
  records: number;
  completedTasks: number;
  minutes: number | null;
  accrued: number | null;
  paid: number | null;
}

export interface JournalPayment {
  id: string;
  day: string;
  amount: number;
  description: string | null;
}

export interface AssignableWork {
  workId: number;
  title: string;
  status: string;
  laborPrice: number;
  repair: JournalRepair;
  customer: DayCustomer;
  vehicle: VehicleRef;
}

export interface WorkerJournal {
  summary: JournalSummary;
  days: JournalDay[];
  current: AssignableWork[];
  payments: JournalPayment[];
}

export interface AssignableList {
  works: AssignableWork[];
}

export interface MediaImage {
  url: string;
  width: number;
  height: number;
}

export interface AdminBanner {
  id: number;
  title: string;
  altText: string;
  destination: string;
  destinationLabel: string | null;
  status: string;
  position: number | null;
  desktop: MediaImage;
  mobile: MediaImage | null;
}

export interface BannerDestination {
  key: string;
  label: string;
}

export interface BannerList {
  banners: AdminBanner[];
  destinations: BannerDestination[];
}

export interface BannerUpload {
  key: string;
  width: number;
  height: number;
  warnings: string[];
}

export interface BannerUploadResult {
  upload: BannerUpload;
}

export interface AdminStory {
  id: number;
  title: string | null;
  status: string;
  error: string | null;
  publishRequested: boolean;
  hasVideo: boolean;
  hasPoster: boolean;
  durationMs: number | null;
  posterUrl: string | null;
  videoUrl: string | null;
}

export interface StoryList {
  stories: AdminStory[];
  transcoder: boolean;
}

export interface StoryResult {
  story: AdminStory;
}

export interface ReferenceRecord {
  id: number;
  identifier: string;
  identifierType: string;
  name: string | null;
  make: string | null;
  model: string | null;
  yearText: string | null;
  engine: string | null;
  status: string;
  archivedAt: string | null;
}

export interface ReferenceList {
  records: ReferenceRecord[];
  total: number;
}

export interface StockItem {
  id: number;
  article: string | null;
  name: string | null;
  brand: string | null;
  unit: string | null;
  quantity: number | null;
  price: number | null;
  status: string;
}

export interface StockSummary {
  total: number;
  inStock: number;
  outOfStock: number;
  needsReview: number;
}

export interface StockList {
  items: StockItem[];
  total: number;
  summary: StockSummary;
}

export interface VinRequest {
  id: number;
  part: string | null;
  createdAt: string;
}

export interface VinGroup {
  vin: string;
  phone: string | null;
  requests: VinRequest[];
}

export interface VinHistory {
  vinData: VinGroup[];
}

export interface ArticleProduct {
  guid: string;
  brand: string;
  article: string;
  name: string;
  exact: boolean;
  stockCount: number;
}

export interface ArticleResult {
  products: ArticleProduct[];
}

export interface CostStock {
  key: string;
  city: string;
  delivery: string;
  price: number;
  cost: number | null;
  margin: number | null;
  inventory: number | null;
  warehouse: string | null;
}

export interface CostOffer {
  key: string;
  brand: string;
  name: string;
  article: string;
  supplier: string;
  stocks: CostStock[];
}

export interface CostOffers {
  originals: CostOffer[];
  analogs: CostOffer[];
  discountPercent: number;
}

export interface PurchaseVisit {
  id: number;
  status: string;
  label: string | null;
}

export interface PurchaseContext {
  customerId: number;
  name: string;
  vehicles: CustomerVehicle[];
  visits: PurchaseVisit[];
}
