import {createHmac,randomBytes,randomUUID} from 'node:crypto';
import {sha256,countryCodes,leverTarget} from './validation.mjs';
import {loadConfiguration,connectorFor} from './provider.mjs';
import {SERVICE_ORIGIN} from './applications.mjs';
import {createDiscoveryKeywordMatcher,DISCOVERY_KEYWORD_MATCHING_VERSION} from './discovery-keywords.mjs';
import {approvedCVTitle} from './cv-search-terms.mjs';
import {employmentLabel,publicGreenhouseTerms} from '../shared/published-job-terms.mjs';
import {sourceRecord,parseDiscoverySourceIdentity} from '../shared/discovery-source-identity.mjs';

export const DISCOVERY_LIMITS=Object.freeze({maxSources:4,pageSize:50,maxJobsPerSource:500,maxCachedSources:128,maxCustomCachedSources:96,maxCacheBytes:512*1024,maxResponseBytes:4*1024*1024,freshMilliseconds:10*60000,staleMilliseconds:24*3600000,sourceMilliseconds:10000,requestMilliseconds:5000,leaseMilliseconds:20000,requestsPerMinute:120,customRequestsPerMinute:60,requestsPerClientMinute:20,unknownClientRequestsPerMinute:6,upstreamRequestsPerMinute:60,customUpstreamRequestsPerMinute:30,refreshesPerClientMinute:8});
export const DISCOVERY_NOTICE='Search covers only the selected public employer boards. Results can change or close; open the employer posting to confirm requirements and location eligibility.';
export const PUBLIC_SEARCH_NOTICE='In-app employer-board search is unavailable while source display rights are reviewed. CV matching uses only Headcount Labs Saudi listings when that feed is configured. You can still save a job link yourself.';
const CATALOG_INPUT=[
  ['greenhouse','global','canonical','Canonical'],
  ['greenhouse','global','doordashusa','DoorDash'],
  ['lever','global','spotify','Spotify'],
  ['greenhouse','global','freenome','Freenome'],
  ['greenhouse','global','duolingo','Duolingo'],
  ['lever','global','lyrahealth','Lyra Health'],
  ['lever','global','zoox','Zoox'],
  ['greenhouse','global','tamara','Tamara','SA'],
  ['greenhouse','global','brkz','BRKZ','SA'],
  ['lever','global','soum','Soum','SA'],
];
const UUID=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const SAUDI_CV_SOURCE = 'headcount:sa';
const HEADCOUNT_JOB_URL = 'https://api.headcountlabs.com/v1/jobs';
const HEADCOUNT_ATTRIBUTION = 'Job data: Headcount Labs (https://headcountlabs.com), ODbL 1.0. Job descriptions belong to their employers. Location data © OpenStreetMap contributors and Overture Maps.';
const HEADCOUNT_PAGE_SIZE = 60;
const HEADCOUNT_POSTINGS_LIMIT = 40;
const HEADCOUNT_ALTERNATIVES_LIMIT = 12;
const HEADCOUNT_PAGES_HEADER = 'X-Career-Saudi-CV-Pages';
const HEADCOUNT_RETRY_KEY = 'headcount_retry_until';
const HEADCOUNT_TITLE_LIMIT = 200;
// Leave time for transport before the iPhone's 12-second request timeout.
const HEADCOUNT_SEARCH_MILLISECONDS = 10_000;
class DiscoveryError extends Error {constructor(code,message,status=400,retrySeconds=0){super(message);this.code=code;this.status=status;this.retrySeconds=retrySeconds}}
const invalid=(message='Use a supported employer board and valid search filters.')=>{throw new DiscoveryError('invalid_query',message)};
const json=(status,data,headers={})=>new Response(JSON.stringify(data),{status,headers:{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Referrer-Policy':'no-referrer',...headers}});
const fold=value=>value.normalize('NFKD').replace(/\p{M}/gu,'').toLowerCase();
const saudiLocations=new Map([
  ['الرياض','riyadh'],['جدة','jeddah'],['الدمام','dammam'],['الخبر','khobar'],['al khobar','khobar'],
  ['السعودية','saudi arabia'],['المملكة العربية السعودية','saudi arabia']
]);
const locationNames=new RegExp(`(?<![\\p{L}\\p{N}])(?:${[...saudiLocations.keys()].join('|')})(?![\\p{L}\\p{N}])`,'gu');
function bilingualLocation(folded){
  return folded.replace(/\s+/gu,' ').replace(locationNames,name=>saudiLocations.get(name)).replace(/ *[,،] */gu,', ');
}
function plain(value,max){
  if(typeof value!=='string')return '';
  const decoded=value.slice(0,20000).replace(/&(#x[0-9a-f]+|#\d+|amp|lt|gt|quot|apos|nbsp);/gi,(whole,entity)=>{
    if(entity[0]!=='#')return ({amp:'&',lt:'<',gt:'>',quot:'"',apos:"'",nbsp:' '})[entity.toLowerCase()]??' ';
    const n=entity[1].toLowerCase()==='x'?parseInt(entity.slice(2),16):Number(entity.slice(1));return n>0&&n<=0x10ffff&&!(n>=0xd800&&n<=0xdfff)?String.fromCodePoint(n):' ';
  }).replace(/<(script|style)\b[^>]*>[\s\S]*?<\/\1>/gi,' ').replace(/<[^>]*>/g,' ').replace(/[^\x20-\x7e\x80-\uffff]|[<>\u202a-\u202e\u2066-\u2069]/g,' ').replace(/\s+/gu,' ').trim();
  return [...decoded].slice(0,max).join('');
}
export const DISCOVERY_SOURCES=Object.freeze(CATALOG_INPUT.map(([provider,region,board,name,employerCountry])=>
  Object.freeze({...sourceRecord(provider,region,board,name),...(employerCountry ? {employerCountry} : {})})));
export const DEFAULT_DISCOVERY_SOURCES=Object.freeze(DISCOVERY_SOURCES.filter(s=>s.employerCountry==='SA').map(s=>s.id));

/** Only an ATS identity is accepted. No supplied URL is ever fetched. */
export function parseDiscoverySource(value){
  const source=parseDiscoverySourceIdentity(value,invalid);
  return DISCOVERY_SOURCES.find(item=>item.id===source.id)??source;
}

function parseQuery(url){
  if(url.search.length>9000)invalid('The search request is too long.');
  const p=url.searchParams,allowed=new Set(['source','q','location','remote','cursor']);
  for(const key of p.keys())if(!allowed.has(key)||key!=='source'&&p.getAll(key).length!==1)invalid('The search contains unsupported or repeated filter fields.');
  const sourceValues=p.getAll('source');if(sourceValues.length>DISCOVERY_LIMITS.maxSources)invalid('Choose at most four employer boards per search.');
  const sources=(sourceValues.length?sourceValues:DEFAULT_DISCOVERY_SOURCES).map(parseDiscoverySource);
  if(new Set(sources.map(s=>s.id)).size!==sources.length)invalid('Choose each employer board only once.');
  const q=p.get('q')??'',location=p.get('location')??'',remote=p.get('remote')??'any',cursor=p.get('cursor');
  if([...q].length>120||[...location].length>100||/[^\x20-\x7e\x80-\uffff]/.test(q+location)||!['any','remote'].includes(remote))invalid('Use up to 120 keyword characters, 100 location characters and a valid remote filter.');
  const query={sources,q:fold(q.trim()),location:fold(location.trim()),remote};
  const queryHash=sha256(JSON.stringify({sources:sources.map(s=>s.id),q:query.q,location:query.location,remote}));
  let page=null;
  if(cursor!==null){
    if(cursor.length>512||!/^[A-Za-z0-9_-]+$/.test(cursor))invalid('This page cursor is invalid. Start a new search.');
    try{page=JSON.parse(Buffer.from(cursor,'base64url').toString('utf8'))}catch{invalid('This page cursor is invalid. Start a new search.')}
    if(!page||Object.keys(page).sort().join(',')!=='o,q,s,v'||page.v!==1||!Number.isInteger(page.o)||page.o<=0||page.o>=DISCOVERY_LIMITS.maxSources*DISCOVERY_LIMITS.maxJobsPerSource||page.o%DISCOVERY_LIMITS.pageSize||page.q!==queryHash||typeof page.s!=='string'||!/^[a-f0-9]{64}$/.test(page.s))invalid('The page cursor does not match these filters. Start a new search.');
  }
  return {...query,queryHash,page};
}
const arabicRemote=/(?<![\p{L}\p{N}])(?:عن بعد|من المنزل)(?![\p{L}\p{N}])/u;
const arabicNotRemote=/(?<![\p{L}\p{N}])(?:(?:ليس|ليست|غير|غير متاح|لا يوجد|لا يتوفر|لا يتيح|لا يمكن) (?:العمل |عمل )?(?:عن بعد|من المنزل)|لا يسمح (?:بالعمل |ب)?(?:عن بعد|من المنزل)|(?:عن بعد|من المنزل) (?:غير متاح|غير مسموح|غير ممكن|جزييا)|هجين|مختلط|حضوري|في المكتب|من المكتب|في مقر العمل)(?![\p{L}\p{N}])/u;
function remoteValue(job,provider,location){
  if(provider==='lever'&&['remote','hybrid','on-site'].includes(job.workplaceType))return job.workplaceType==='remote';
  const label=fold(location).replace(/\s+/gu,' ');
  if(/\b(?:not remote|no remote|hybrid|on[ -]?site|office[ -]based)\b/.test(label)||arabicNotRemote.test(label))return false;
  if(/\b(?:remote|home[ -]based)\b/.test(label)||arabicRemote.test(label))return true;
  return null;
}
function timestamp(value,now){
  if(typeof value!=='string'||value.length>64)return null;
  const parts=value.match(/^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)$/);
  if(!parts)return null;
  const [,year,month,day,hour,minute,second]=parts.map(Number);
  if(year<1970||month<1||month>12||day<1||day>new Date(Date.UTC(year,month,0)).getUTCDate()||hour>23||minute>59||second>59)return null;
  const date=Date.parse(value);return Number.isFinite(date)&&date>=0&&date<=now+60000?new Date(date).toISOString():null;
}
export function normalizeDiscoveryJob(raw,source,now=Date.now()){
  if(!raw||typeof raw!=='object'||Array.isArray(raw))return null;
  let id,title,location,country=null,summary='',publishedAt=null,updatedAt=null,url;
  if(source.provider==='lever'){
    if(typeof raw.id!=='string'||!UUID.test(raw.id))return null;id=raw.id.toLowerCase();title=plain(raw.text,250);
    const locations=[raw.categories?.location,...(Array.isArray(raw.categories?.allLocations)?raw.categories.allLocations.slice(0,20):[])].filter(x=>typeof x==='string');
    location=plain([...new Set(locations)].join(' · '),500);
    if(typeof raw.country==='string'&&countryCodes.has(raw.country.toUpperCase()))country=raw.country.toUpperCase();
    summary=plain(raw.descriptionPlain??raw.openingPlain,300);url=source.boardUrl+'/'+id;
  }else{
    if(!(Number.isSafeInteger(raw.id)&&raw.id>0||typeof raw.id==='string'&&/^[1-9]\d{0,19}$/.test(raw.id)))return null;
    // Prospect posts are open-ended talent pools, not a specific advertised vacancy.
    if(raw.internal_job_id===null)return null;
    id=String(raw.id);title=plain(raw.title,250);location=plain(raw.location?.name,500);
    publishedAt=timestamp(raw.first_published,now);updatedAt=timestamp(raw.updated_at,now);url=source.boardUrl+'/jobs/'+id;
  }
  if(!title)return null;
  const terms = source.provider === 'greenhouse' ? publicGreenhouseTerms(raw.metadata) : {};
  const commitment = source.provider === 'lever' ? employmentLabel(raw.categories?.commitment) : undefined;
  if (commitment) terms.publishedEmploymentType = commitment;
  return {...terms,id:source.id+':'+id,sourceId:source.id,sourceName:source.name,provider:source.provider,title,company:source.name,url,location,country,remote:remoteValue(raw,source.provider,location),summary,publishedAt,updatedAt};
}

function cvFeedTitles(url) {
  const values = url.searchParams.getAll('title');
  if (url.search.length > 9_000 || [...url.searchParams.keys()].some(key => key !== 'title') ||
      values.length > 6 || values.some(value => value.length > 120 || /[^\x20-\x7e\x80-\uffff]/.test(value))) {
    invalid('Use up to six role titles of 120 characters each.');
  }
  // Older clients can send free text. Only catalog output may reach the listings provider.
  const titles = new Map();
  let omitted = false;
  for (const value of values) {
    if (!value.trim()) continue;
    const title = approvedCVTitle(value);
    const key = title?.toLowerCase();
    if (key !== value.toLowerCase()) omitted = true;
    if (title && !titles.has(key)) titles.set(key, title);
  }
  return {titles: [...titles.values()], omitted};
}

function saudiPostingWindowStart(now) {
  const day = 86_400_000, saudiOffset = 3 * 3_600_000;
  return Math.floor((now + saudiOffset) / day) * day - saudiOffset - 29 * day;
}

function headcountRequest(titles, now) {
  const url = new URL(HEADCOUNT_JOB_URL);
  url.search = new URLSearchParams({
    country: 'SA', currentness: 'current', stale: 'false', posting_status: 'listed',
    posted_since: new Date(saudiPostingWindowStart(now)).toISOString(),
    fields: 'job_id,currentness,stale,title,postings',
    limit: String(HEADCOUNT_PAGE_SIZE)
  });
  const selected = [];
  for (const title of titles) {
    const expression = [...selected, title].map(term => '"' + term + '"').join(' OR ');
    if (expression.length <= HEADCOUNT_TITLE_LIMIT) selected.push(title);
  }
  if (selected.length === 1) url.searchParams.set('title', selected[0]);
  if (selected.length > 1) url.searchParams.set('title_advanced', selected.map(title => '"' + title + '"').join(' OR '));
  return {url, limited: selected.length < titles.length};
}

function hasPublicContact(value) {
  return /@|(?:\+966|0)\s*5(?:[\s.-]?\d){8}/u.test(value);
}

function headcountPostingURL(raw) {
  if (typeof raw !== 'string' || raw.length > 2048 || /[^\x20-\x7e\x80-\uffff]|[\s\\]/.test(raw)) return null;
  try {
    const url = new URL(raw), host = url.hostname;
    if (url.protocol !== 'https:' || url.username || url.password || url.port || !/^[a-z0-9.-]+\.[a-z][a-z0-9-]+$/.test(host) ||
        host === 'linkedin.com' || host.endsWith('.linkedin.com') || /\.(?:local|internal|localhost)$/.test(host)) return null;
    const privatePath = /^(?:invites?|invitations?|candidates?|applicants?|auth|session|reset|verify|magic-link|personal-invite|password[-_]reset)(?:[-_].*)?$/i;
    for (const rawPart of url.pathname.split('/')) {
      const part = decodeURIComponent(rawPart);
      if (part === '.' || part === '..' || /[@%/\\]/u.test(part) || hasPublicContact(part) || privatePath.test(part)) return null;
    }
    const postingKeys = new Set(['jobid', 'ghjid', 'job', 'postingid', 'requisitionid', 'reqid', 'positionid', 'vacancyid', 'jobreqid', 'source', 'leversource', 'leverorigin']);
    for (const [key, value] of url.searchParams) {
      const normalized = key.toLowerCase().replace(/[_-]/g, '');
      if ((!postingKeys.has(normalized) && !/^utm_(?:source|medium|campaign|term|content|id)$/i.test(key)) ||
          !/^[a-z0-9._~-]{1,150}$/i.test(value) || hasPublicContact(value)) return null;
    }
    url.hash = '';
    return url.href;
  } catch { return null; }
}

function onlySaudiWorksites(location) {
  return location?.country === 'SA' &&
    (location.alternatives == null || (Array.isArray(location.alternatives) &&
      location.alternatives.length <= HEADCOUNT_ALTERNATIVES_LIMIT && location.alternatives.every(place => place?.country === 'SA')));
}

function publishedSaudiPay(posting, location) {
  if (posting.pay?.state !== 'known' || !onlySaudiWorksites(location)) return null;
  const value = posting.pay.value;
  if (!value || typeof value !== 'object' || (Array.isArray(value.ranges) && value.ranges.length > 1)) return null;
  const {min, max, currency, interval} = (Array.isArray(value.ranges) ? value.ranges[0] : null) ?? value;
  const amount = number => Number.isFinite(number) && number >= 0 && number <= Number.MAX_SAFE_INTEGER;
  if (typeof currency !== 'string' || !/^[A-Z]{3}$/.test(currency) || !['hour', 'month', 'year'].includes(interval) ||
      (min == null && max == null) || (min != null && !amount(min)) || (max != null && !amount(max)) ||
      (min != null && max != null && min > max)) return null;
  return {min: min ?? null, max: max ?? null, currency, interval};
}

function headcountJobs(data, now) {
  if (!Array.isArray(data?.data) || data.data.length > HEADCOUNT_PAGE_SIZE ||
      (data.next_cursor != null && (typeof data.next_cursor !== 'string' || data.next_cursor.length > 2048))) {
    throw sourceError('source_response_invalid', 'The Saudi listings feed returned unexpected data.');
  }
  const jobs = new Map();
  const since = saudiPostingWindowStart(now), checkedAt = new Date(now).toISOString();
  let limited = false;
  for (const row of data.data) {
    if (row?.stale === true) continue;
    if (typeof row?.currentness === 'string' && row.currentness.trim() && row.currentness !== 'current') continue;
    if (typeof row?.job_id !== 'string' || !UUID.test(row.job_id) ||
        row.currentness !== 'current' || row.stale !== false || !Array.isArray(row.postings) || !row.postings.length ||
        row.title?.state !== 'known') {
      limited = true;
      continue;
    }
    const title = plain(row.title?.value, 250);
    if (!title) { limited = true; continue; }
    if (hasPublicContact(title)) continue;
    let candidate;
    if (row.postings.length > HEADCOUNT_POSTINGS_LIMIT) limited = true;
    for (const posting of row.postings.slice(0, HEADCOUNT_POSTINGS_LIMIT)) {
      if (posting?.source === 'linkedin') continue;
      if (!posting?.posting_status || typeof posting.posting_status !== 'string') { limited = true; continue; }
      if (posting.posting_status !== 'listed') continue;
      const publishedAt = timestamp(posting.source_posted_at, now);
      if (publishedAt && (Date.parse(publishedAt) < since || Date.parse(publishedAt) > now)) continue;
      if (posting.location?.state !== 'known') { limited = true; continue; }
      const primary = posting.location.value;
      if (primary?.alternatives != null && (!Array.isArray(primary.alternatives) ||
          primary.alternatives.length > HEADCOUNT_ALTERNATIVES_LIMIT)) limited = true;
      const alternatives = Array.isArray(primary?.alternatives) ? primary.alternatives.slice(0, HEADCOUNT_ALTERNATIVES_LIMIT) : [];
      const places = [primary, ...alternatives];
      if (places.some(place => !countryCodes.has(place?.country))) limited = true;
      const location = places.find(place => place?.country === 'SA');
      if (!location) continue;
      if (!publishedAt) { limited = true; continue; }
      const check = posting.latest_application_check;
      const lastCheck = timestamp(check?.checked_at, now);
      if (lastCheck && lastCheck >= publishedAt && ['closed', 'broken'].includes(check.result)) continue;
      const url = posting.posting_url?.state === 'known' ? headcountPostingURL(posting.posting_url.value) : null;
      if (!url) { limited = true; continue; }
      if (candidate && candidate.publishedAt >= publishedAt) continue;
      if (posting.attribution?.required === true) { limited = true; continue; }
      const city = plain(location.city, 150);
      if (hasPublicContact(city)) continue;
      const pay = publishedSaudiPay(posting, primary);
      candidate = {id: SAUDI_CV_SOURCE + ':' + row.job_id.toLowerCase(), sourceId: SAUDI_CV_SOURCE,
        sourceName: 'Headcount Labs', provider: 'headcount', attribution: HEADCOUNT_ATTRIBUTION,
        title, company: '', url,
        location: city ? city + ', Saudi Arabia' : 'Saudi Arabia', country: 'SA',
        remote: typeof location.remote === 'boolean' ? location.remote : null, summary: '',
        ...(pay ? {publishedPay: pay} : {}),
        publishedAt, updatedAt: null, checkedAt, stale: false, autoApplySupported: false};
    }
    if (candidate && (!jobs.has(candidate.id) || jobs.get(candidate.id).publishedAt < candidate.publishedAt)) {
      jobs.set(candidate.id, candidate);
    }
  }
  return {jobs, nextCursor: data.next_cursor, limited};
}

// Capability is evaluated when a page is read, outside the shared board cache.
// A single boolean is public. Application preparation revalidates the posting
// and the member's private profile before it can create a dispatchable attempt.
function withApplicationSupport(jobs, env, now) {
  let config;
  try { config = loadConfiguration(env); } catch { /* Keep public search usable. */ }
  return jobs.map(job => {
    let autoApplySupported = false;
    if (job.provider === 'lever' && !job.stale && config?.connectors.length) {
      try {
        const target = leverTarget(job.url);
        autoApplySupported = target?.key === job.id && connectorFor(config, target, env, now).supported;
      } catch { /* A malformed historical posting is still manual. */ }
    }
    return {...job, autoApplySupported};
  });
}

function sourceError(code,message,retrySeconds=60){return new DiscoveryError(code,message,503,retrySeconds)}
function retrySeconds(header,now){
  if(typeof header!=='string')return 60;
  const milliseconds=/^\d+$/.test(header)?Number(header)*1000:Date.parse(header)-now;
  return Number.isFinite(milliseconds)&&milliseconds>0?Math.max(1,Math.ceil(milliseconds/1000)):60;
}
async function readJSON(response,signal){
  // A rejected response still owns a transport, including before a reader exists.
  // Cleanup must not delay or replace the original validation/timeout error.
  const rejectResponse=error=>{try{void response.body?.cancel().catch(()=>{})}catch{}throw error};
  if(!/^application\/json\b/i.test(response.headers.get('content-type')??''))rejectResponse(sourceError('source_response_invalid','The employer board returned an unexpected response.'));
  const length=Number(response.headers.get('content-length')??0);if(!Number.isFinite(length)||length>DISCOVERY_LIMITS.maxResponseBytes)rejectResponse(sourceError('source_response_large','This employer board exceeds the supported response size.'));
  const reader=response.body?.getReader();if(!reader)throw sourceError('source_response_invalid','The employer board returned no readable data.');
  let cancelled=false;
  const cancel=()=>{if(cancelled)return;cancelled=true;try{void reader.cancel().catch(()=>{})}catch{}};
  signal.addEventListener('abort',cancel,{once:true});
  let bytes=0;const chunks=[];
  const requireActive=()=>{if(signal.aborted){cancel();throw sourceError('source_timeout','The employer board did not respond in time.')}};
  try{
    for(;;){requireActive();let part;try{part=await reader.read()}catch{requireActive();throw sourceError('source_unavailable','The employer board could not be refreshed.')}const {done,value}=part;if(done)break;bytes+=value.byteLength;if(bytes>DISCOVERY_LIMITS.maxResponseBytes){cancel();throw sourceError('source_response_large','This employer board exceeds the supported response size.')}chunks.push(value)}
    requireActive();
    try{return JSON.parse(Buffer.concat(chunks).toString('utf8'))}catch{throw sourceError('source_response_invalid','The employer board returned unreadable job data.')}
  }finally{signal.removeEventListener('abort',cancel);reader.releaseLock()}
}

// Preserve only the public page-count choice before stripping internal identity headers.
export function requestsSecondCVPage(request) {
  return request.method === 'GET' && request.headers.get(HEADCOUNT_PAGES_HEADER) === '2' &&
    new URL(request.url).pathname === '/api/discovery/saudi-cv';
}

/** Injection is available only to executable tests; no request/environment can replace the upstream. */
function buildDiscoveryHandler({fetchImpl=fetch,clock=Date.now}={},legacyAdapterTests=false){
  return async function handleDiscovery(request,env,includeSecondPage=requestsSecondCVPage(request)){
    const url=new URL(request.url);if(!url.pathname.startsWith('/api/discovery/'))return null;
    try{
      if(url.origin!==SERVICE_ORIGIN||request.headers.get('host')&&request.headers.get('host')!==url.host)throw new DiscoveryError('host_denied','Use the Career Finder HTTPS address.',403);
      if(request.headers.get('origin')&&request.headers.get('origin')!==SERVICE_ORIGIN||request.headers.get('sec-fetch-site')==='cross-site')throw new DiscoveryError('origin_denied','Open discovery from Career Finder.',403);
      if(request.method!=='GET')return json(405,{ok:false,error:{code:'method_not_allowed',message:'Discovery supports GET requests only.'}},{Allow:'GET'});
      if(url.pathname==='/api/discovery/sources'){
        if(url.search)invalid('The source catalog does not accept search parameters.');
        return json(200,{ok:true,version:1,
          defaultSources:legacyAdapterTests?DEFAULT_DISCOVERY_SOURCES:[],
          sources:legacyAdapterTests?DISCOVERY_SOURCES:[],
          limits:{maxSources:DISCOVERY_LIMITS.maxSources,pageSize:DISCOVERY_LIMITS.pageSize,maxJobsPerSource:DISCOVERY_LIMITS.maxJobsPerSource},
          notice:legacyAdapterTests?DISCOVERY_NOTICE:PUBLIC_SEARCH_NOTICE});
      }
      const cvFeed = url.pathname === '/api/discovery/saudi-cv';
      if (!cvFeed && url.pathname !== '/api/discovery/search') return json(404,{ok:false,error:{code:'not_found',message:'This discovery route does not exist.'}});
      if (!cvFeed && !legacyAdapterTests) return json(503,{ok:false,error:{code:'source_rights_limited',message:PUBLIC_SEARCH_NOTICE}});
      const cvDeadline = cvFeed ? clock() + HEADCOUNT_SEARCH_MILLISECONDS : null;
      const {titles, omitted} = cvFeed ? cvFeedTitles(url) : {titles: [], omitted: false};
      const query = cvFeed ? null : parseQuery(url);
      if (cvFeed && !env.CAREER_HEADCOUNT_API_KEY) return json(200, {ok: true, version: 1, status: 'unconfigured', jobs: [], limited: omitted});
      if(!env.DB)throw new DiscoveryError('discovery_unavailable','Public job discovery is temporarily unavailable.',503);
      const db=env.DB,now=()=>clock(),statement=(sql,...args)=>db.prepare(sql).bind(...args),first=(sql,...args)=>statement(sql,...args).first(),run=(sql,...args)=>statement(sql,...args).run();
      const minute=()=>Math.floor(now()/60000);
      async function budget(key,limit){
        const row=await first('INSERT INTO discovery_rates(key,window,count) VALUES(?,?,1) ON CONFLICT(key) DO UPDATE SET window=excluded.window,count=CASE WHEN discovery_rates.window=excluded.window THEN discovery_rates.count+1 ELSE 1 END RETURNING count',key,minute());
        if(row.count>limit)throw new DiscoveryError('discovery_rate_limited','Job discovery is busy. Wait briefly before searching again.',429,Math.max(1,Math.ceil((60000-now()%60000)/1000)));
      }
      await run('DELETE FROM discovery_rates WHERE window<?',minute()-10);
      const catalogIds=DISCOVERY_SOURCES.map(s=>s.id),customQuery=query?.sources.some(s=>!catalogIds.includes(s.id));
      if(customQuery)await budget('requests:custom',DISCOVERY_LIMITS.customRequestsPerMinute);
      await budget('requests:global',DISCOVERY_LIMITS.requestsPerMinute);
      await run("INSERT OR IGNORE INTO meta(key,value) VALUES('discovery_rate_salt',?)",randomBytes(32).toString('hex'));
      const salt=(await first("SELECT value FROM meta WHERE key='discovery_rate_salt'")).value;
      const clientIP=request.headers.get('cf-connecting-ip'),client=createHmac('sha256',salt).update(Math.floor(now()/86400000)+'|'+(clientIP??'unidentified-client')).digest('hex');
      await budget('requests:'+client,clientIP?DISCOVERY_LIMITS.requestsPerClientMinute:DISCOVERY_LIMITS.unknownClientRequestsPerMinute);
      if (!cvFeed) await run('DELETE FROM discovery_cache WHERE stale_until<=? AND lease_until<=? AND retry_at<=?',now(),now(),now());

      const headcountPaused = seconds => new DiscoveryError('headcount_rate_limited', 'The licensed Saudi feed requested a pause.', 429, seconds);
      async function checkHeadcountPause() {
        const pause = await first('SELECT value FROM meta WHERE key=?', HEADCOUNT_RETRY_KEY);
        const remaining = Math.ceil((Number(pause?.value ?? 0) - now()) / 1_000);
        if (remaining > 0) throw headcountPaused(remaining);
      }

      async function getJSON(address,deadline,source){
        // address is built below from a validated token and a fixed documented API host.
        if(!catalogIds.includes(source.id))await budget('upstream:custom',DISCOVERY_LIMITS.customUpstreamRequestsPerMinute);
        await budget('upstream:global',DISCOVERY_LIMITS.upstreamRequestsPerMinute);
        // Budget writes yield to other searches that can persist a provider cooldown.
        if (cvFeed) await checkHeadcountPause();
        const remaining=Math.min(DISCOVERY_LIMITS.requestMilliseconds,deadline-now());if(remaining<=0)throw sourceError('source_timeout','The employer board did not respond in time.');
        const controller=new AbortController();let timer;
        const timeout=new Promise((_,reject)=>{timer=setTimeout(()=>{controller.abort();reject(sourceError('source_timeout','The employer board did not respond in time.'))},remaining)});
        const work=(async()=>{
          const headers = {Accept:'application/json','User-Agent':'CareerFinder/0.4 (+https://career-finder.example/support)'};
          if (source.id === SAUDI_CV_SOURCE && address.startsWith(HEADCOUNT_JOB_URL + '?')) {
            headers.Authorization = 'Bearer ' + env.CAREER_HEADCOUNT_API_KEY;
          }
          let response;try{response=await fetchImpl(address,{method:'GET',headers,redirect:'manual',signal:controller.signal})}catch{throw sourceError('source_unavailable','The employer board could not be reached.')}
          if(response.status!==200){
            void response.body?.cancel().catch(()=>{});
            if([404,410].includes(response.status))throw sourceError('board_missing','This employer board is unavailable or has moved.',600);
            if(response.status===429)throw sourceError('source_rate_limited','The employer board requested a pause. Try again later.',retrySeconds(response.headers.get('retry-after'),now()));
            if(response.status>=300&&response.status<400)throw sourceError('source_redirected','This employer board moved. Choose its current supported board URL.',600);
            throw sourceError('source_unavailable','The employer board could not be refreshed.');
          }
          return {data:await readJSON(response,controller.signal),cacheable:!/(?:^|,)\s*no-store\s*(?:,|$)/i.test(response.headers.get('cache-control')??'')};
        })();
        try{return await Promise.race([work,timeout])}finally{clearTimeout(timer)}
      }
      if (cvFeed) {
        // The vendor returns private, no-store. Keep each result transient and cap free quota consumption.
        const stamp = now();
        const search = headcountRequest(titles, stamp);
        const requestPage = async address => {
          // A known hold should not consume page or upstream quota.
          await checkHeadcountPause();
          await budget('headcount:global', 8);
          await budget('headcount:' + client, 3);
          const {data} = await getJSON(address.href, cvDeadline, {id: SAUDI_CV_SOURCE});
          return headcountJobs(data, now());
        };
        const fetchPage = requestPage;
        const recordPause = async error => {
          const until = Math.min(8_640_000_000_000_000, now() + error.retrySeconds * 1_000);
          await run('INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE CAST(excluded.value AS INTEGER)>CAST(meta.value AS INTEGER)',
            HEADCOUNT_RETRY_KEY, String(until));
        };
        try {
          let page;
          let usedFallback = false;
          try {
            page = await fetchPage(search.url);
          } catch (error) {
            if (error?.code !== 'source_timeout' || !search.url.searchParams.has('title_advanced') ||
                request.signal.aborted || cvDeadline - now() < 1_000) throw error;
            page = await fetchPage(headcountRequest(titles.slice(0, 1), stamp).url);
            usedFallback = true;
          }
          let limited = omitted || page.limited || search.limited || usedFallback;
          if (page.nextCursor) {
            // Clients that accept only 60 jobs keep the original one-page response.
            if (includeSecondPage === true && !usedFallback &&
                !request.signal.aborted && cvDeadline - now() >= 1_000) {
              const nextURL = new URL(search.url);
              nextURL.searchParams.set('cursor', page.nextCursor);
              try {
                const next = await fetchPage(nextURL);
                for (const [id, job] of next.jobs) {
                  const previous = page.jobs.get(id);
                  if (!previous || previous.publishedAt < job.publishedAt) page.jobs.set(id, job);
                }
                limited ||= next.limited || Boolean(next.nextCursor);
              } catch (error) {
                if (!(error instanceof DiscoveryError)) throw error;
                if (error.code === 'source_rate_limited') await recordPause(error);
                limited = true;
              }
            } else {
              limited = true;
            }
          }
          return json(200, {ok: true, version: 1, status: 'complete', jobs: [...page.jobs.values()], limited,
            attribution: HEADCOUNT_ATTRIBUTION, sourceUrl: 'https://headcountlabs.com/',
            licenseUrl: 'https://opendatacommons.org/licenses/odbl/1-0/'},
            {Link: '<https://opendatacommons.org/licenses/odbl/1-0/>; rel="license"'});
        } catch (error) {
          if (error?.code !== 'source_rate_limited') throw error;
          await recordPause(error);
          throw headcountPaused(error.retrySeconds);
        }
      }
      async function retrieve(source){
        const deadline=now()+DISCOVERY_LIMITS.sourceMilliseconds,items=[];let limited=false,invalidRows=0,bytes=2,interruption=null,retryAt=0,cacheable=true;
        const seen=new Set();
        function accept(rows){
          for(const raw of rows){
            const job=normalizeDiscoveryJob(raw,source,now());if(!job){if(raw?.internal_job_id!==null)invalidRows++;continue}if(seen.has(job.id))continue;
            const size=Buffer.byteLength(JSON.stringify(job))+1;if(items.length>=DISCOVERY_LIMITS.maxJobsPerSource||bytes+size>DISCOVERY_LIMITS.maxCacheBytes){limited=true;break}
            seen.add(job.id);items.push(job);bytes+=size;
          }
        }
        if(source.provider==='greenhouse'){
          const response=await getJSON(`https://boards-api.greenhouse.io/v1/boards/${encodeURIComponent(source.board)}/jobs`,deadline,source);
          const {data}=response;cacheable&&=response.cacheable;
          if(!data||!Array.isArray(data.jobs)||!data.meta||!Number.isInteger(data.meta.total)||data.meta.total<0)throw sourceError('source_response_invalid','The employer board returned incomplete job data.');
          accept(data.jobs);if(data.meta.total>data.jobs.length||data.jobs.length>DISCOVERY_LIMITS.maxJobsPerSource)limited=true;
        }else{
          const host=source.region==='eu'?'https://api.eu.lever.co':'https://api.lever.co';
          for(let skip=0;skip<DISCOVERY_LIMITS.maxJobsPerSource;skip+=100){
            let rows;
            try{const response=await getJSON(`${host}/v0/postings/${encodeURIComponent(source.board)}?mode=json&limit=100&skip=${skip}`,deadline,source);rows=response.data;cacheable&&=response.cacheable}
            catch(error){
              // A later transient failure must not erase already validated pages.
              // Keep missing boards, redirects and malformed data on their existing failure path.
              if(!items.length||!(error instanceof DiscoveryError)||!['source_timeout','source_unavailable','source_rate_limited','discovery_rate_limited'].includes(error.code))throw error;
              interruption=error;retryAt=Math.min(8640000000000000,now()+Math.max(1,error.retrySeconds)*1000);break;
            }
            if(!Array.isArray(rows)||rows.length>100)throw sourceError('source_response_invalid','The employer board returned an unexpected job page.');
            accept(rows);if(rows.length<100)break;if(limited||skip+100>=DISCOVERY_LIMITS.maxJobsPerSource){limited=true;break}
          }
        }
        if(invalidRows&&!items.length)throw sourceError('source_response_invalid','The employer board returned no usable job records.');
        const error=interruption?{code:interruption.code,message:interruption.code==='discovery_rate_limited'?'The public fetch budget is busy. Try this board again shortly.':interruption.message}:invalidRows?{code:'source_incomplete',message:'Some employer records could not be read; only validated postings are shown.'}:null;
        // A transient interruption is partial via its error; limited still describes existing data caps.
        return {jobs:items,limited:limited||invalidRows>0,error,retryAt,cacheable};
      }
      function view(source,row,state,error=null){
        let jobs=[];
        const usable=row?.checked_at&&row.stale_until>now()&&state!=='unavailable';
        if(usable){try{jobs=JSON.parse(row.jobs_json);if(!Array.isArray(jobs)||jobs.length>DISCOVERY_LIMITS.maxJobsPerSource)throw Error('invalid-cache')}catch{jobs=[];state='unavailable';error={code:'source_cache_invalid',message:'This source needs to be refreshed before its jobs can be shown.'}}}
        else if(state!=='unavailable')state='unavailable';
        const status={id:source.id,name:source.name,provider:source.provider,boardUrl:source.boardUrl,status:state,checkedAt:usable&&state!=='unavailable'?row.checked_at:null,availableCount:jobs.length,matchedCount:0,limited:Boolean(row?.limited),error};
        return {source:status,jobs:jobs.map(job=>({...job,checkedAt:row.checked_at,stale:state==='stale'}))};
      }
      async function sourceJobs(source){
        let row=await first('SELECT * FROM discovery_cache WHERE id=?',source.id);
        if(row?.checked_at&&row.expires_at>now())return view(source,row,'cached',row.error_code?{code:row.error_code,message:row.error_message}:null);
        if(row&&row.retry_at>now())return view(source,row,row.checked_at&&row.stale_until>now()?'stale':'unavailable',{code:row.error_code??'source_waiting',message:row.error_message??'This employer board requested a pause.'});
        if(!row){
          await run(`INSERT OR IGNORE INTO discovery_cache(id) SELECT ? WHERE (SELECT COUNT(*) FROM discovery_cache)<? AND (?=1 OR (SELECT COUNT(*) FROM discovery_cache WHERE id NOT IN (${catalogIds.map(()=>'?').join(',')}))<?)`,source.id,DISCOVERY_LIMITS.maxCachedSources,catalogIds.includes(source.id)?1:0,...catalogIds,DISCOVERY_LIMITS.maxCustomCachedSources);
          row=await first('SELECT * FROM discovery_cache WHERE id=?',source.id);
          if(!row)return view(source,null,'unavailable',{code:'source_capacity',message:'The public source cache is busy. Try this board again later.'});
        }
        const claim=randomUUID(),claimed=await run('UPDATE discovery_cache SET claim=?,lease_until=? WHERE id=? AND lease_until<=? AND retry_at<=? AND expires_at<=?',claim,now()+DISCOVERY_LIMITS.leaseMilliseconds,source.id,now(),now(),now());
        if(claimed.meta.changes!==1){
          const latest=await first('SELECT * FROM discovery_cache WHERE id=?',source.id);
          if(latest?.expires_at>now())return view(source,latest,'cached',latest.error_code?{code:latest.error_code,message:latest.error_message}:null);
          return view(source,latest,latest?.checked_at&&latest.stale_until>now()?'stale':'unavailable',{code:'source_refreshing',message:'This employer board is already being refreshed. Search again shortly.'});
        }
        try{
          await budget('refreshes:'+client,DISCOVERY_LIMITS.refreshesPerClientMinute);
          const result=await retrieve(source),observedAt=now(),checkedAt=new Date(observedAt).toISOString();
          const retryAt=result.retryAt;
          if(!result.cacheable){
            const cleared=await run("UPDATE discovery_cache SET jobs_json='[]',checked_at=NULL,expires_at=0,stale_until=0,retry_at=?,claim=NULL,lease_until=0,limited=0,error_code=NULL,error_message=NULL WHERE id=? AND claim=? AND lease_until>?",retryAt,source.id,claim,now());
            if(cleared.meta.changes!==1){const latest=await first('SELECT * FROM discovery_cache WHERE id=?',source.id);return view(source,latest,latest?.expires_at>now()?'cached':'stale',{code:'source_refreshing',message:'This employer board changed during refresh. Search again to check it.'})}
            return {...view(source,{jobs_json:JSON.stringify(result.jobs),checked_at:checkedAt,stale_until:observedAt+DISCOVERY_LIMITS.staleMilliseconds,limited:result.limited},'fresh',result.error),ephemeral:true};
          }
          const expiresAt=retryAt?Math.min(observedAt+DISCOVERY_LIMITS.freshMilliseconds,retryAt):observedAt+DISCOVERY_LIMITS.freshMilliseconds;
          const saved=await run('UPDATE discovery_cache SET jobs_json=?,checked_at=?,expires_at=?,stale_until=?,retry_at=?,claim=NULL,lease_until=0,limited=?,error_code=?,error_message=? WHERE id=? AND claim=? AND lease_until>?',JSON.stringify(result.jobs),checkedAt,expiresAt,observedAt+DISCOVERY_LIMITS.staleMilliseconds,retryAt,result.limited?1:0,result.error?.code??null,result.error?.message??null,source.id,claim,now());
          if(saved.meta.changes!==1){const latest=await first('SELECT * FROM discovery_cache WHERE id=?',source.id);return view(source,latest,latest?.expires_at>now()?'cached':'stale',{code:'source_refreshing',message:'This employer board changed during refresh. Search again to check it.'})}
          const latest=await first('SELECT * FROM discovery_cache WHERE id=?',source.id);return view(source,latest,'fresh',result.error);
        }catch(error){
          const known=error instanceof DiscoveryError?error:sourceError('source_unavailable','The employer board could not be refreshed.');
          const message=known.code==='discovery_rate_limited'?'The public fetch budget is busy. Try this board again shortly.':known.message;
          const retryAt=Math.min(8640000000000000,now()+Math.max(1,known.retrySeconds)*1000);
          if(known.code==='board_missing')await run("UPDATE discovery_cache SET jobs_json='[]',checked_at=NULL,expires_at=0,stale_until=0,limited=0,retry_at=?,claim=NULL,lease_until=0,error_code=?,error_message=? WHERE id=? AND claim=?",retryAt,known.code,message,source.id,claim);
          else await run('UPDATE discovery_cache SET retry_at=?,claim=NULL,lease_until=0,error_code=?,error_message=? WHERE id=? AND claim=?',retryAt,known.code,message,source.id,claim);
          const latest=await first('SELECT * FROM discovery_cache WHERE id=?',source.id);return view(source,latest,latest?.checked_at&&latest.stale_until>now()?'stale':'unavailable',{code:known.code,message});
        }
      }
      const results=await Promise.all(query.sources.map(sourceJobs));
      const location=bilingualLocation(query.location);
      const matchesKeywords=createDiscoveryKeywordMatcher(query.q),matched=results.map(result=>{
        const jobs=result.jobs.filter(job=>{
          const label=fold(job.location);
          return matchesKeywords(job.title+' '+job.company+' '+job.summary)
            && (!location||label.includes(query.location)||bilingualLocation(label).includes(location))
            && (query.remote!=='remote'||job.remote===true);
        }).sort((a,b)=>a.title.localeCompare(b.title,'en')||a.id.localeCompare(b.id,'en'));
        result.source.matchedCount=jobs.length;return jobs;
      });
      // Round-robin board results keep a large employer from hiding the other selected sources.
      const jobs=[];for(let i=0;matched.some(rows=>rows.length>i);i++)for(const rows of matched)if(rows[i])jobs.push(rows[i]);
      // A matching-rule change invalidates old offsets through the existing
      // discovery_changed recovery path, even while board metadata stays cached.
      // A no-store board can paginate only while its freshly fetched content remains identical.
      const snapshot=sha256(JSON.stringify({matching:DISCOVERY_KEYWORD_MATCHING_VERSION,...(location?{locations:'sa-bilingual-v1'}:{}),sources:results.map(result=>({id:result.source.id,checkedAt:result.ephemeral?null:result.source.checkedAt,rows:result.jobs.map(job=>job.id),content:sha256(JSON.stringify(result.jobs.map(job=>({...job,checkedAt:result.ephemeral?undefined:job.checkedAt,stale:undefined}))))}))}));
      if(query.page&&query.page.s!==snapshot)throw new DiscoveryError('discovery_changed','These employer results changed. Start a new search before loading another page.',409);
      const offset=query.page?.o??0,next=offset+DISCOVERY_LIMITS.pageSize,nextCursor=next<jobs.length?Buffer.from(JSON.stringify({v:1,o:next,q:query.queryHash,s:snapshot})).toString('base64url'):null;
      const sources=results.map(result=>result.source),status=sources.every(s=>s.status==='unavailable')?'unavailable':sources.some(s=>['stale','unavailable'].includes(s.status)||s.limited||s.error)?'partial':'complete';
      const limited=sources.some(s=>s.limited),notice=DISCOVERY_NOTICE+(limited?' One or more boards reached a job or data-size limit. Filters apply to the retained subset.':'');
      return json(200,{ok:true,version:1,generatedAt:new Date(now()).toISOString(),status,jobs:withApplicationSupport(jobs.slice(offset,next),env,now()),sources,nextCursor,totalMatches:jobs.length,limited,notice});
    }catch(error){
      const known=error instanceof DiscoveryError?error:new DiscoveryError('discovery_unavailable','Public job discovery is temporarily unavailable. Your saved applications are unchanged.',503);
      return json(known.status,{ok:false,error:{code:known.code,message:known.message}},known.status===429?{'Retry-After':String(known.retrySeconds||60)}:{});
    }
  };
}
export function createDiscoveryHandler(options){return buildDiscoveryHandler(options)}
// Only isolated adapter tests import this. The production handler has no reopening option.
export function createLegacyDiscoveryHandlerForTests(options){return buildDiscoveryHandler(options,true)}
export const handleDiscovery=createDiscoveryHandler();
