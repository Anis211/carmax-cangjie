export interface NamedRef {
  id: number;
  name: string;
}

export interface SessionClient {
  name: string | null;
  phone: string | null;
  email?: string | null;
}

export interface SessionCar {
  vin: string | null;
  make: string | null;
  model: string | null;
  year: number | null;
  color: string | null;
  licensePlate: string | null;
}

export interface SessionBooking {
  id: number;
  appointmentAt: string | null;
  status: string;
}

export interface SessionSummary {
  id: number;
  userId: number;
  reservationId: number | null;
  status: string;
  source: string;
  boxNumber: number | null;
  createdAt: string;
  updatedAt: string;
  endedAt: string | null;
  unreadCount: number;
  assignedWorker: NamedRef | null;
  client: SessionClient;
  car: SessionCar;
  booking: SessionBooking | null;
}

export interface SessionList {
  sessions: SessionSummary[];
}

export interface WorkerRef {
  id: number | null;
  name: string | null;
  phone: string | null;
}

export interface WorkPart {
  id: string;
  recordId: number;
  name: string;
  partNumber: string;
  quantity: number;
  unitPrice: number;
  totalPrice: number;
  priceStatus: string;
  status: string;
  partOrderItemId: number | null;
}

export interface VisitWork {
  id: string;
  recordId: number;
  name: string;
  description: string;
  status: string;
  cost: number;
  costStatus: string;
  paymentMethod: string | null;
  notificationStatus: string;
  assignedWorker: WorkerRef;
  notes: string[];
  parts: WorkPart[];
}

export interface PastRepair {
  id: string;
  name: string;
  description: string;
  cost: number;
  reservationId: number;
  appointmentAt: string | null;
}

export interface OrderItem {
  id: string;
  sourceItemId: number;
  name: string;
  brand: string;
  article: string;
  quantity: number;
  price: number;
  status: string;
  paid: boolean;
  paymentMethod: string | null;
  deliveryLabel: string | null;
}

export interface OrderClient {
  id?: number;
  name: string | null;
  phone: string | null;
}

export interface OrderFamily {
  id: string;
  recordId: number;
  reservationId: number | null;
  sourceId: string;
  orderDate: string | null;
  status: string;
  total: number;
  items: OrderItem[];
  client?: OrderClient;
}

export interface Estimate {
  knownParts: number;
  knownRepair: number;
  knownTotal: number;
  isPartial: boolean;
  pendingCount: number;
}

export interface DiscountInfo {
  percent: number;
  saved: number;
}

export interface PaymentSummary {
  total: number;
  amountPaid: number;
  outstanding: number;
  paymentRequired: boolean;
  discount: DiscountInfo | null;
}

export interface PickupInfo {
  status: string;
  notifiedAt: string | null;
}

export interface SessionDetail extends SessionSummary {
  assignedWorkers: NamedRef[];
  currentWork: VisitWork[];
  pastRepairs: PastRepair[];
  purchasedParts: OrderFamily[];
  estimate: Estimate | null;
  payment: PaymentSummary | null;
  notes: string[];
  pickup: PickupInfo;
}

export interface SessionEvent {
  id: number;
  direction: string;
  type: string;
  payload: Record<string, Object>;
  createdAt: string;
}

export interface PendingDecision {
  id: number;
  partName: string;
  status: string;
}

export interface SessionPage {
  session: SessionDetail;
  events: SessionEvent[];
  more: boolean;
  watermark: number;
  pendingDecisions: PendingDecision[];
}

export interface DraftItem {
  localId: string;
  name: string;
  quantity: number;
  position?: string;
  notes?: string;
  quantityUnspecified?: boolean;
}

export interface PartsDraft {
  id: number;
  items: DraftItem[];
  version: number;
  stage: string;
}

export interface DraftResult {
  draft: PartsDraft;
}

export interface RequestLine {
  id: number;
  name: string;
  quantity: number | null;
  hasArticle: boolean;
}

export interface RequestSummary {
  id: number;
  status: string;
  revision: number;
  publishedAt: string | null;
  lines: RequestLine[];
}

export interface DraftRef {
  id: number;
  version: number;
}

export interface RequestStatus {
  request: RequestSummary | null;
  draft: DraftRef | null;
  unpublishedChanges: boolean;
}

export interface WorkLogPart {
  id: number;
  name: string;
  quantity: number;
  status: string;
  selected: boolean;
}

export interface WorkerChoice {
  id: number;
  workerId: string;
  name: string;
}

export interface WorkPrefill {
  workName: string | null;
  description: string | null;
  cost: string | null;
}

export interface WorkLogForm {
  sessionId: number;
  currentVisitTotal: string;
  assignedWorkerId: number | null;
  parts: WorkLogPart[];
  workers: WorkerChoice[];
  prefill: WorkPrefill;
  submissionKey: string;
}

export interface WorkLogResult {
  workLog: WorkLogForm;
}

export interface LoggedWork {
  status: string;
  workId: number;
}

export interface PaymentTarget {
  kind: string;
  recordId: string;
  parentId: number;
  name: string;
  amount: number;
  quantity: number | null;
  orderLabel: string | null;
  paymentMethod: string | null;
  attachable: boolean;
  locked?: boolean;
}

export interface TargetList {
  targets: PaymentTarget[];
}

export interface WarningBucket {
  count: number;
  names: string[];
}

export interface EndWarnings {
  pendingClientReply: WarningBucket;
  pendingAdminDecisions: WarningBucket;
  pendingAnalogChoices: WarningBucket;
}

export interface EndConfirmation {
  sessionId: number;
  clientName: string;
  carLabel: string;
  plate: string;
  phoneNumber: string | null;
  submissionKey: string;
  payment: PaymentSummary | null;
  warnings: EndWarnings;
}

export interface PickupResult {
  status: string;
}

export interface EndResult {
  status: string;
  pickup: PickupResult;
}

export interface BookingCar {
  color: string | null;
  make: string | null;
  model: string | null;
  year: number | null;
  vin?: string | null;
  licensePlate?: string | null;
}

export interface BookingSummary {
  id: number;
  appointmentAt: string | null;
  status: string;
  isOverdue: boolean;
  client: SessionClient;
  car: BookingCar;
  estimate: Estimate | null;
  payment: PaymentSummary | null;
  reservationCode?: string;
}

export interface TodayBookings {
  active: BookingSummary[];
  completed: BookingSummary[];
}

export interface BookingCounts {
  all: number;
  scheduled?: number;
  completed?: number;
  cancelled?: number;
  overdue: number;
}

export interface BookingPage {
  bookings: BookingSummary[];
  hasMore: boolean;
  nextOffset: number;
  counts: BookingCounts;
}

export interface BookingDetail extends BookingSummary {
  reservationCode: string;
  notes: string[];
  currentWork: VisitWork[];
  pastRepairs: PastRepair[];
  purchasedParts: OrderFamily[];
}

export interface BookingResult {
  booking: BookingDetail;
}

export interface OrderPage {
  orders: OrderFamily[];
  hasMore: boolean;
}

export interface PartsRevenue {
  revenue: number;
  paid: number;
  unpaid: number;
  margin: number;
  orderCount: number;
  itemCount: number;
}

export interface RepairRevenue {
  revenue: number;
  inProgress: number;
  workCount: number;
  completedWorkCount: number;
  pendingWorkCount: number;
}

export interface DashboardCar {
  make: string | null;
  model: string | null;
  plate: string | null;
  vinTail: string | null;
}

export interface DashboardSession {
  id: number;
  status: string;
  boxNumber: number | null;
  startedAt: string;
  endedAt: string | null;
  durationMinutes: number | null;
  client: SessionClient;
  car: DashboardCar;
  worker: NamedRef | null;
}

export interface DashboardSessions {
  active: DashboardSession[];
  closed: DashboardSession[];
  activeCount: number;
  closedCount: number;
}

export interface EarnedWork {
  workId: string;
  title: string | null;
  amount: number;
  completedAt: string | null;
  client: string | null;
}

export interface WorkerEarning {
  id: number;
  name: string;
  speciality: string;
  earned: number;
  workCount: number;
  outstanding: number;
  works: EarnedWork[];
  hasMoreWorks: boolean;
}

export interface WorkerEarnings {
  workers: WorkerEarning[];
  totalEarned: number;
  totalWorkCount: number;
}

export interface RevenueSplit {
  parts: number;
  repair: number;
  total: number;
  partsShare: number;
}

export interface RecentOrder {
  recordId: number;
  sourceId: string;
  orderDate: string | null;
  attached: boolean;
  client: OrderClient;
  itemCount: number;
  total: number;
}

export interface OperationsDashboard {
  revenue: RevenueSplit;
  parts: PartsRevenue;
  repair: RepairRevenue;
  sessions: DashboardSessions;
  workers: WorkerEarnings;
  recentOrders: RecentOrder[];
}

export interface ChatComponent {
  key: string;
  props: Record<string, Object>;
}

export interface ChatMessage {
  id?: number;
  role: string;
  text: string | null;
  component: ChatComponent | null;
}

export interface ChatHistory {
  messages: ChatMessage[];
}

export interface ChatReply {
  message: ChatMessage;
}

export interface ArrivalCandidate {
  reservationId: number;
  plate: string;
  clientName: string | null;
  carLabel: string | null;
  appointmentAt: string | null;
  label: string;
}

export interface WalkInPrefill {
  boxNumber: number | null;
  plate: string | null;
  make: string | null;
  model: string | null;
}

export interface ArrivalOutcome {
  outcome: string;
  sessionId?: number;
  reservationId?: number;
  plate?: string;
  clientName?: string | null;
  carLabel?: string | null;
  boxNumber?: number | null;
  assignedWorkerId?: number | null;
  occupiedBoxes?: number[];
  workers?: NamedRef[];
  candidates?: ArrivalCandidate[];
  walkIn?: WalkInPrefill;
  status?: string;
}

export interface StartedSession {
  sessionId: number;
}

export interface PartsRequestRow {
  id: number;
  sessionId: number | null;
  status: string;
  revision: number;
  publishedAt: string | null;
  customer: SessionClient;
  vehicle: RequestVehicle;
  worker: NamedRefNullable;
  lineCount: number;
  withArticle: number;
  activeSearches: number;
  lineNames: string[];
}

export interface RequestVehicle {
  vin: string | null;
  plate: string | null;
  label: string | null;
}

export interface NamedRefNullable {
  id: number | null;
  name: string | null;
}

export interface PartsRequestList {
  requests: PartsRequestRow[];
}

export interface SearchJob {
  id: number;
  status: string;
  error: string | null;
  query: string;
}

export interface SearchCandidate {
  id: number;
  rank: number;
  brand: string;
  article: string;
  name: string;
  source: string;
  verdict: string;
  vendorPrice: number | null;
  availability: number | null;
  deliveryStart: string | null;
}

export interface SearchResult {
  stale: boolean;
  staleReason: string | null;
  candidates: SearchCandidate[];
}

export interface RequestDetailLine {
  id: number;
  name: string;
  quantity: number | null;
  placement: string | null;
  notes: string | null;
  removed: boolean;
  article: string | null;
  articleSource: string | null;
  articleBrand: string | null;
  articleName: string | null;
  inBasket: boolean;
  basketNote: string | null;
  job: SearchJob | null;
  activeJob: SearchJob | null;
  result: SearchResult | null;
}

export interface RequestTotals {
  lines: number;
  withArticle: number;
  inBasket: number;
  activeSearches: number;
}

export interface PartsRequestDetail {
  request: PartsRequestRow;
  lines: RequestDetailLine[];
  summary: RequestTotals;
}

export interface RequestActionReply {
  detail: PartsRequestDetail;
}

export interface WorkerProfile {
  id: number;
  name: string;
  speciality: string | null;
}

export interface WorkerStage {
  key: string;
  label: string;
}

export interface WorkerVehicle {
  make: string | null;
  model: string | null;
  plate: string | null;
}

export interface WorkerRepairRow {
  id: number;
  status: string;
  boxNumber: number | null;
  role: string;
  customerName: string | null;
  vehicle: WorkerVehicle;
  stage: WorkerStage | null;
}

export interface WorkerBays {
  boxNumbers: number[];
  occupiedBoxes: number[];
}

export interface WorkerRepairs {
  worker: WorkerProfile;
  repairs: WorkerRepairRow[];
  bays: WorkerBays;
}

export interface WorkerReport {
  id: number;
  kind: string;
  title: string | null;
  text: string | null;
  stage: WorkerStage | null;
  author: string | null;
  mine: boolean;
  createdAt: string;
}

export interface WorkerWork {
  id: number;
  title: string;
  status: string;
  worker: string | null;
}

export interface WorkerPartsRequest {
  id: number;
  status: string;
  lines: RequestLine[];
}

export interface WorkerRepairDetail extends WorkerRepairRow {
  customer: SessionClient;
  reports: WorkerReport[];
  works: WorkerWork[];
  partsRequests: WorkerPartsRequest[];
}

export interface WorkerRepairResult {
  repair: WorkerRepairDetail;
  bays: WorkerBays;
}

export interface SelectionItem {
  id: number;
  brand: string;
  article: string;
  name: string;
  quantity: number;
  unitCost: number | null;
  unitPrice: number | null;
  linePrice: number | null;
}

export interface SelectionCart {
  items: SelectionItem[];
  lineCount: number;
  itemCount: number;
  costTotal: number;
  customerTotal: number;
  customerTotalComplete: boolean;
}

export interface SelectionVehicle {
  key: string;
  kind: string;
  vin: string;
  label: string | null;
}

export interface SelectionContext {
  orderId: number;
  ref: string;
  vehicles: SelectionVehicle[];
}

export interface SelectionPage {
  context: SelectionContext;
  cart: SelectionCart;
}

export interface OpenedSearch {
  requestId: number | null;
  created: boolean;
}

export interface DemoOutcome {
  status: string;
  message: string;
}
