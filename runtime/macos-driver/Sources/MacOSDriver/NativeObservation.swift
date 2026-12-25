import Foundation
import Security

enum NativeAttributeAvailability: String, Codable, Sendable { case available, absent, unsupported, failed, omitted, redacted }
enum NativeObservationValue: Codable, Sendable, Equatable {
    case string(String), boolean(Bool), integer(Int64), number(Double), point(x: Double, y: Double), size(width: Double, height: Double), range(location: Int, length: Int)
    private enum K: String, CodingKey { case type, value, x, y, width, height, location, length }
    init(from decoder: Decoder) throws { let c=try decoder.container(keyedBy:K.self); switch try c.decode(String.self,forKey:.type) {
    case "string": self = .string(String(try c.decode(String.self,forKey:.value).prefix(4096)))
    case "boolean": self = .boolean(try c.decode(Bool.self,forKey:.value))
    case "integer": self = .integer(try c.decode(Int64.self,forKey:.value))
    case "number": let n=try c.decode(Double.self,forKey:.value); guard n.isFinite else { throw DecodingError.dataCorruptedError(forKey:.value,in:c,debugDescription:"nonfinite") }; self = .number(n)
    case "point": let x=try c.decode(Double.self,forKey:.x),y=try c.decode(Double.self,forKey:.y); guard x.isFinite && y.isFinite else { throw DecodingError.dataCorruptedError(forKey:.x,in:c,debugDescription:"nonfinite") }; self = .point(x:x,y:y)
    case "size": let w=try c.decode(Double.self,forKey:.width),h=try c.decode(Double.self,forKey:.height); guard w.isFinite && h.isFinite else { throw DecodingError.dataCorruptedError(forKey:.width,in:c,debugDescription:"nonfinite") }; self = .size(width:w,height:h)
    case "range": self = .range(location:try c.decode(Int.self,forKey:.location),length:try c.decode(Int.self,forKey:.length))
    default: throw DecodingError.dataCorruptedError(forKey:.type,in:c,debugDescription:"unsupported") } }
    func encode(to encoder: Encoder) throws { var c=encoder.container(keyedBy:K.self); switch self {
    case .string(let v): try c.encode("string",forKey:.type); try c.encode(String(v.prefix(4096)),forKey:.value)
    case .boolean(let v): try c.encode("boolean",forKey:.type); try c.encode(v,forKey:.value)
    case .integer(let v): try c.encode("integer",forKey:.type); try c.encode(v,forKey:.value)
    case .number(let v): guard v.isFinite else { throw EncodingError.invalidValue(v,.init(codingPath:encoder.codingPath,debugDescription:"nonfinite")) }; try c.encode("number",forKey:.type); try c.encode(v,forKey:.value)
    case .point(let x,let y): guard x.isFinite && y.isFinite else { throw EncodingError.invalidValue(self,.init(codingPath:encoder.codingPath,debugDescription:"nonfinite point")) }; try c.encode("point",forKey:.type); try c.encode(x,forKey:.x); try c.encode(y,forKey:.y)
    case .size(let w,let h): guard w.isFinite && h.isFinite else { throw EncodingError.invalidValue(self,.init(codingPath:encoder.codingPath,debugDescription:"nonfinite size")) }; try c.encode("size",forKey:.type); try c.encode(w,forKey:.width); try c.encode(h,forKey:.height)
    case .range(let l,let n): try c.encode("range",forKey:.type); try c.encode(l,forKey:.location); try c.encode(n,forKey:.length) } }
}
struct NativeObservationFailure: Codable, Sendable, Equatable { let context:String; let kind:String; let nativeCode:Int32?; let nodeOrdinal:Int?; let childIndex:Int?
    enum CodingKeys:String,CodingKey { case context,kind; case nativeCode="native_code"; case nodeOrdinal="node_ordinal"; case childIndex="child_index" }
    init(context:String,kind:String,nativeCode:Int32?=nil,nodeOrdinal:Int?=nil,childIndex:Int?=nil){self.context=String(context.prefix(64));self.kind=String(kind.prefix(64));self.nativeCode=nativeCode;self.nodeOrdinal=nodeOrdinal;self.childIndex=childIndex}
}
struct NativeAttributeObservation: Codable, Sendable, Equatable { let name:String; let availability:NativeAttributeAvailability; let value:NativeObservationValue?; let failure:NativeObservationFailure?; let settable:Bool?
    init(name:String,availability:NativeAttributeAvailability,value:NativeObservationValue?=nil,failure:NativeObservationFailure?=nil,settable:Bool?=nil,secure:Bool=false){self.name=String(name.prefix(128));self.availability=secure ? .redacted : availability;self.value=secure ? nil : value;self.failure=failure;self.settable=settable}
    enum CodingKeys:String,CodingKey { case name,availability,value,failure,settable }
}
struct NativeObservationScope: Codable, Sendable, Equatable { let description:String; let maximumDepth:Int; let maximumNodes:Int; let maximumPages:Int; let pageSize:Int
 enum CodingKeys:String,CodingKey { case description; case maximumDepth="maximum_depth"; case maximumNodes="maximum_nodes"; case maximumPages="maximum_pages"; case pageSize="page_size" }
 init(description:String,maximumDepth:Int,maximumNodes:Int,maximumPages:Int,pageSize:Int){self.description=String(description.prefix(256));self.maximumDepth=max(0,min(24,maximumDepth));self.maximumNodes=max(1,min(1500,maximumNodes));self.maximumPages=max(1,min(1500,maximumPages));self.pageSize=max(1,min(128,pageSize))} }
enum NativeCoverageVerdict:String,Codable,Sendable { case unique,ambiguous,notFoundComplete="not_found_complete",incomplete }
struct NativeObservationCoverage: Codable, Sendable, Equatable { let verdict:NativeCoverageVerdict; let visitedNodes:Int; let truncationReasons:[String]; let failures:[NativeObservationFailure]
 init(verdict:NativeCoverageVerdict,visitedNodes:Int,truncationReasons:[String],failures:[NativeObservationFailure]){self.verdict=verdict;self.visitedNodes=max(0,visitedNodes);self.truncationReasons=Array(truncationReasons.prefix(32).map{String($0.prefix(64))});self.failures=Array(failures.prefix(128))}
 enum CodingKeys:String,CodingKey { case verdict; case visitedNodes="visited_nodes"; case truncationReasons="truncation_reasons"; case failures }
}
struct NativeObservedNode: Codable, Sendable, Equatable {
    let token: String
    let role: String?
    let attributes: [NativeAttributeObservation]
    let actions: [String]
    let childCount: Int?
    let parentToken: String?
    let continuationToken: String?
    let ref: NativeTargetRef?
    enum CodingKeys: String, CodingKey { case token, role, attributes, actions; case parentToken = "parent_token"; case childCount = "child_count"; case continuationToken = "continuation_token"; case ref }
    init(token: String, role: String? = nil, attributes: [NativeAttributeObservation], actions: [String] = [], childCount: Int? = nil,
         continuationToken: String? = nil, ref: NativeTargetRef? = nil, parentToken: String? = nil) {
        self.token = String(token.prefix(128)); self.role = role.map { String($0.prefix(128)) }
        self.attributes = Array(attributes.prefix(64)); self.actions = Array(actions.prefix(64).map { String($0.prefix(128)) })
        self.parentToken = parentToken
        self.childCount = childCount; self.continuationToken = continuationToken; self.ref = ref
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = try c.decode(String.self, forKey: .token); role = try c.decodeIfPresent(String.self, forKey: .role)
        attributes = try c.decode([NativeAttributeObservation].self, forKey: .attributes)
        actions = try c.decode([String].self, forKey: .actions); childCount = try c.decodeIfPresent(Int.self, forKey: .childCount)
        continuationToken = try c.decodeIfPresent(String.self, forKey: .continuationToken)
        parentToken = try c.decodeIfPresent(String.self, forKey: .parentToken)
        ref = try c.decodeIfPresent(NativeTargetRef.self, forKey: .ref)
        guard (parentToken == nil || (parentToken != token && !(parentToken?.isEmpty ?? true) && (parentToken?.count ?? 0) <= 128)), token.count <= 128, (role?.count ?? 0) <= 128, attributes.count <= 64,
              actions.count <= 64, actions.allSatisfy({ $0.count <= 128 }), (childCount ?? 0) >= 0,
              (continuationToken?.count ?? 0) <= 256, (ref?.elementToken.count ?? 0) <= 128,
              (ref?.windowToken.count ?? 0) <= 128 else {
            throw DecodingError.dataCorruptedError(forKey: .token, in: c, debugDescription: "Observation node exceeds its bounds")
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(token, forKey: .token); try c.encodeIfPresent(role, forKey: .role)
        try c.encode(attributes, forKey: .attributes); try c.encode(actions, forKey: .actions)
        try c.encodeIfPresent(childCount, forKey: .childCount); try c.encodeIfPresent(continuationToken, forKey: .continuationToken)
        try c.encodeIfPresent(parentToken, forKey: .parentToken)
        try c.encodeIfPresent(ref, forKey: .ref)
    }
}
struct NativeObservation: Codable, Sendable, Equatable { let generation:Int; let scope:NativeObservationScope; let nodes:[NativeObservedNode]; let coverage:NativeObservationCoverage
 let windowWitness: String?
 let containerWitnesses: [String:String]?
 let selectedWindow: Bool?
 init(generation:Int,scope:NativeObservationScope,nodes:[NativeObservedNode],coverage:NativeObservationCoverage,windowWitness:String? = nil,selectedWindow:Bool? = nil,containerWitnesses:[String:String]? = nil){self.generation=max(0,generation);self.scope=scope;self.nodes=Array(nodes.prefix(max(0,min(scope.maximumNodes,1500))));self.coverage=coverage;self.windowWitness=windowWitness;self.selectedWindow=selectedWindow;self.containerWitnesses=containerWitnesses}
 enum CodingKeys:String,CodingKey { case generation,scope,nodes,coverage; case windowWitness="window_witness",selectedWindow="selected_window",containerWitnesses="container_witnesses" }
}
struct NativeObservationResponseEnvelope: Codable, Sendable, Equatable { let schema:String; let schemaVersion:Int; let requestID:String; let result:NativeObservation
 enum CodingKeys:String,CodingKey { case schema,result; case schemaVersion="schema_version"; case requestID="request_id" }
 init(requestID:String,result:NativeObservation){self.schema="macos.driver.native_observation_response";self.schemaVersion=2;self.requestID=String(requestID.prefix(128));self.result=result}
 init(from decoder:Decoder)throws{let c=try decoder.container(keyedBy:CodingKeys.self);let schema=try c.decode(String.self,forKey:.schema);let version=try c.decode(Int.self,forKey:.schemaVersion);let requestID=try c.decode(String.self,forKey:.requestID);guard schema=="macos.driver.native_observation_response",version==2,!requestID.isEmpty,requestID.count<=128 else{throw DecodingError.dataCorruptedError(forKey:.schema,in:c,debugDescription:"Unsupported observation response envelope")};self.schema=schema;self.schemaVersion=version;self.requestID=requestID;self.result=try c.decode(NativeObservation.self,forKey:.result)}
 func encode(to encoder:Encoder)throws{var c=encoder.container(keyedBy:CodingKeys.self);try c.encode("macos.driver.native_observation_response",forKey:.schema);try c.encode(2,forKey:.schemaVersion);try c.encode(requestID,forKey:.requestID);try c.encode(result,forKey:.result)}
}
struct NativeContinuationScope: Hashable, Sendable { let value:String }
struct NativeContinuationGrant: Sendable, Equatable { let scope:NativeContinuationScope; let generation:UInt64; let parentToken:String; let offset:Int; let pageSize:Int; let remainingNodes:Int; let remainingPages:Int; let deadlineNanoseconds:UInt64 }
enum NativeContinuationError:Error,Equatable { case invalid,expired,wrongScope,staleGeneration,wrongParent,bounds }
protocol NativeObservationMonotonicClock { var nowNanoseconds:UInt64 { get } }
/// Confined to one AX worker. Token strings are opaque random map keys; authority is never decoded from them.
final class NativeContinuationVault {
 private struct Entry { let scope:NativeContinuationScope;let generation:UInt64;let parent:String;let offset:Int;let pageSize:Int;let nodes:Int;let pages:Int;let deadline:UInt64;let expiry:UInt64 }
 private let clock:NativeObservationMonotonicClock; private let random:(Int)throws->Data; private let maximumEntries:Int; private var entries:[String:Entry]=[:]
 init(maximumEntries:Int=512,clock:NativeObservationMonotonicClock,random:@escaping(Int)throws->Data={n in var d=Data(count:n);let s=d.withUnsafeMutableBytes{SecRandomCopyBytes(kSecRandomDefault,n,$0.baseAddress!)};guard s==errSecSuccess else{throw NativeContinuationError.invalid};return d}){self.maximumEntries=min(max(1,maximumEntries),4096);self.clock=clock;self.random=random}
 func issue(scope:NativeContinuationScope,generation:UInt64,parentToken:String,offset:Int,pageSize:Int,remainingNodes:Int,remainingPages:Int,deadlineNanoseconds:UInt64,ttlNanoseconds:UInt64)throws->String{let now=clock.nowNanoseconds;entries=entries.filter{$0.value.expiry>now && $0.value.deadline>now};guard entries.count<maximumEntries,offset>=0,pageSize>0,remainingNodes>0,remainingPages>0,deadlineNanoseconds>now,ttlNanoseconds>0 else{throw NativeContinuationError.bounds};let(exp,over)=now.addingReportingOverflow(ttlNanoseconds);guard !over else{throw NativeContinuationError.bounds};for _ in 0..<8 { let candidate=try random(32).base64EncodedString();if entries[candidate]==nil{entries[candidate]=Entry(scope:scope,generation:generation,parent:parentToken,offset:offset,pageSize:pageSize,nodes:remainingNodes,pages:remainingPages,deadline:deadlineNanoseconds,expiry:exp);return candidate} };throw NativeContinuationError.invalid}
 func consume(_ token:String,scope:NativeContinuationScope,generation:UInt64,parentToken:String,requestedPageSize:Int)throws->NativeContinuationGrant{guard let e=entries[token]else{throw NativeContinuationError.invalid};guard e.scope==scope else{throw NativeContinuationError.wrongScope};guard e.generation==generation else{throw NativeContinuationError.staleGeneration};guard e.parent==parentToken else{throw NativeContinuationError.wrongParent};let now=clock.nowNanoseconds;guard now<e.expiry && now<e.deadline else{entries.removeValue(forKey:token);throw NativeContinuationError.expired};guard requestedPageSize>0 && requestedPageSize<=e.pageSize && requestedPageSize<=e.nodes && e.pages>0 else{throw NativeContinuationError.bounds};let(_,overflow)=e.offset.addingReportingOverflow(requestedPageSize);guard !overflow else{throw NativeContinuationError.bounds};entries.removeValue(forKey:token);return NativeContinuationGrant(scope:e.scope,generation:e.generation,parentToken:e.parent,offset:e.offset,pageSize:requestedPageSize,remainingNodes:e.nodes-requestedPageSize,remainingPages:e.pages-1,deadlineNanoseconds:e.deadline)}
 func consume(_ token:String,scope:NativeContinuationScope,requestedPageSize:Int)throws->NativeContinuationGrant{guard let e=entries[token]else{throw NativeContinuationError.invalid};guard e.scope==scope else{throw NativeContinuationError.wrongScope};let now=clock.nowNanoseconds;guard now<e.expiry && now<e.deadline else{entries.removeValue(forKey:token);throw NativeContinuationError.expired};guard requestedPageSize>0 && requestedPageSize<=e.pageSize && requestedPageSize<=e.nodes && e.pages>0 else{throw NativeContinuationError.bounds};let(_,overflow)=e.offset.addingReportingOverflow(requestedPageSize);guard !overflow else{throw NativeContinuationError.bounds};entries.removeValue(forKey:token);return NativeContinuationGrant(scope:e.scope,generation:e.generation,parentToken:e.parent,offset:e.offset,pageSize:requestedPageSize,remainingNodes:e.nodes-requestedPageSize,remainingPages:e.pages-1,deadlineNanoseconds:e.deadline)}
 /// Issues the next page only from a consumed server grant. The scope, generation,
 /// parent and original action deadline remain fixed across every continuation.
 func issueNext(after grant:NativeContinuationGrant,ttlNanoseconds:UInt64)throws->String{let(nextOffset,overflow)=grant.offset.addingReportingOverflow(grant.pageSize);guard !overflow,grant.remainingPages>0,grant.remainingNodes>0 else{throw NativeContinuationError.bounds};return try issue(scope:grant.scope,generation:grant.generation,parentToken:grant.parentToken,offset:nextOffset,pageSize:grant.pageSize,remainingNodes:grant.remainingNodes,remainingPages:grant.remainingPages,deadlineNanoseconds:grant.deadlineNanoseconds,ttlNanoseconds:ttlNanoseconds)}
}
