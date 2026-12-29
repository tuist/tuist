---
{
  "title": "თვითჰოსტინგი",
  "titleTemplate": ":title | ქეში | სახელმძღვანელოები | Tuist",
  "description": "გაიგეთ, როგორ მოახდინოთ Tuist-ის ქეშის კვანძების თვითჰოსტინგი და რეპლიკაცია Tuist-ის ჰოსტინგირებულ ქსელთან ერთად."
}
---

# ქეშის თვითჰოსტინგი {#self-host-cache}

Tuist-ის ქეში მუშაობს როგორც **კვანძების ქსელი** რომლებიც ერთმანეთში ახდენენ არტეფაქტების რეპლიკაციას. შეგიძლიათ გაუშვათ თქვენი საკუთარი ქეშის კვანძები თქვენს ინფრასტრუქტურაზე, რათა ქეში განთავსდეს თქვენს დეველოპერებთან და CI-სთან ახლოს. ეს ამცირებს ქსელის მანძილს, რომელიც სხვა შემთხვევაში შეაფერხებდა ქეშირების მიერ მოსალოდნელ სიჩქარეს.

თვითჰოსტინგირებული კვანძი არის ერთი კონტეინერი (`ghcr.io/tuist/kura`) რომელიც ინახავს არტეფაქტებს ლოკალურ დისკზე და, როდესაც უერთდება პირების ქსელს, ეკონტაქტება ქსელის დანარჩენ ნაწილს შიდა პირების პორტის გამოყენებით. Tuist მოქმედებს როგორც **საკონტროლო პლანი**: ის ახდენს ტრაფიკის ავთენტიფიკაციას, მართული ქეშის მოცულობის განაწილებას და მოხმარების გაზომვას. ის არასდროს ჩაერევა თქვენს კვანძებში.

> [!NOTE]
> ქეშის კვანძების თვითჰოსტინგი მოითხოვს **Enterprise პაკეტს**.
>
> კვანძები უერთდებიან ან ჰოსტინგირებულ Tuist სერვერს (`https://tuist.dev`) ან თვითჰოსტინგირებულ Tuist სერვერს. Tuist სერვერის თვითჰოსტინგი მოითხოვს ცალკე სერვერის ლიცენზიას. იხილეთ <.localized_link href="/guides/server/self-host/server">სერვერის თვითჰოსტინგის სახელმძღვანელო</.localized_link>.

## ორი ტოპოლოგია {#topologies}

არსებობს თვითჰოსტინგირებული კვანძების გაშვების ორი გზა და რომელს აირჩევთ, სრულად დამოკიდებულია იმაზე, მუშაობს თუ არა თქვენი ანგარიში ასევე **Tuist-ის მიერ მართული** ქეშის რეგიონით.

### ხიდური: Tuist-ის ჰოსტინგირებული ქსელი + თქვენი კვანძები {#topology-bridged}

თქვენი ანგარიში მუშაობს მინიმუმ ერთი Tuist-ის მიერ მართული ქეშის რეგიონით და თქვენი თვითჰოსტინგირებული კვანძები **უერთდებიან ამ ქსელს**. თქვენს კვანძებზე ჩაწერა უწყვეტად ვრცელდება მართულ ქსელში და კვანძი თბება მართული ქსელის არსებული ქეშიდან მასში გაწევრიანებისას. ეს უზრუნველყოფს დაბალი დაყოვნების ქეშს თქვენს რანერებთან ახლოს (რომლებიც ასრულებენ ჩაწერის უმეტეს ნაწილს), ხოლო მათი ჩაწერა კვებავს გაზიარებულ ქეშს. გაითვალისწინეთ, რომ ახალი არტეფაქტები, რომლებიც იწერება სხვაგან მართულ ქსელში **შემდეგ** კვანძის გაწევრიანებისა, ჯერ არ ვრცელდება უკან უწყვეტად; ეს დაგეგმილი გაუმჯობესებაა.

ეს სწორი არჩევანია, როდესაც გსურთ ონ-პრემ ქეშის სიჩქარე, გაზიარებული, მუდმივად ჩართული მართული ქეშის დათმობის გარეშე.

### დამოუკიდებელი: მხოლოდ თქვენი კვანძები {#topology-standalone}

თქვენი ანგარიში მუშაობს **არცერთი** მართული ქეშის რეგიონით. თქვენი კვანძები ქმნიან საკუთარ იზოლირებულ ქსელს თქვენს ინფრასტრუქტურაზე. Tuist-მა ისევ იცის, რომ თქვენი კვანძები არსებობენ (ასე რომ მოხმარება იზომება), მაგრამ **არანაირი მონაცემი არ იცვლება Tuist-ის მიერ მართულ ქსელთან**, რადგან ის არ არსებობს. პირების წევრობა და რეპლიკაცია ხდება მთლიანად თქვენს საკუთარ კვანძებში.

```mermaid
graph LR
  subgraph Bridged
    direction LR
    M[Tuist-managed mesh] <-->|replicate| N1[Your node]
  end
  subgraph Standalone
    direction LR
    N2[Your node] <-->|replicate| N3[Your node]
  end
```

მთავარი განსხვავება კონფიგურაციაში არის ის, რომ **ხიდური** ტოპოლოგია იყენებს **რეგისტრაციას**, სადაც კვანძი ჩატვირთვისას ქმნის გასაღებების წყვილს და Tuist გასცემს მის ქსელის სერტიფიკატს, ხოლო **დამოუკიდებელი** ტოპოლოგია არ იყენებს Tuist-ის მიერ გაცემულ ქსელის სერტიფიკატს. ერთი დამოუკიდებელი კვანძი შეიძლება გაეშვას პირების TLS-ის გამორთვით; მრავალკვანძიანი დამოუკიდებელი ქსელი იყენებს პირების TLS მასალას, რომელსაც თქვენ აწვდით.

## CLI ბოლო წერტილის კონფიგურაცია {#cli-endpoint}

Tuist-ის მართული ქეში იყენებს `https://<account>.cache.tuist.dev`. საკუთარი Tuist სერვერის შემთხვევაში, CLI ქეშის URL-ს იღებს სერვერის `TUIST_CACHE_ENDPOINTS` პარამეტრიდან. მიუთითეთ თქვენი მთავარი ქეშის სერვერის ან load balancer-ის URL. თუ ის რამდენიმე URL-ს შეიცავს, გამოიყენება პირველი.

კერძო/მორგებული ქეშის კვანძების **Tuist-ის ჰოსტინგირებულ სერვერთან**, მიერთებისას, დეველოპერების გარსებსა და CI-ში მკაფიოდ მიუთითეთ ბოლო წერტილი:

```sh
export TUIST_CACHE_ENDPOINT=https://cache.example.com
```

ეს გადაფარვა უპირატესობას ანიჭებს ნებისმიერი ტიპის სერვერს და არასავალდებულოა საკუთარი Tuist სერვერისთვის. Xcode-ის ქეშის დემონისთვის, ხელახლა გაუშვით `tuist setup cache` მისი დაყენების შემდეგ, რათა LaunchAgent-მა მიიღოს განახლებული გარემო. რამდენიმე კვანძისთვის გამოიყენეთ თქვენი load balancer ან DNS მარშრუტიზაციის სახელი.

## წინაპირობები {#prerequisites}


- Docker და Docker Compose (ან კონტეინერების ნებისმიერი runtime)
- მოქმედი Tuist სერვერი (ჰოსტინგირებული ან საკუთარი)
- დისკი ქეშისთვის. ხიდოვანი კვანძი ანგარიშის **სრულ** mesh-ს პირველი მიერთებისას, ამიტომ მონაცემთა ტომი შესაბამისად განსაზღვრეთ.

## საკონტროლო სიბრტყის კლიენტის უზრუნველყოფა {#control-plane-client}

კვანძი იყენებს საკონტროლო სიბრტყის კლიენტის მოწმობას ქეშის მოთხოვნების ავთენტიფიკაციისთვის (ტოკენის ინტროსპექცია), dashboard-ზე ანგარიშგებისა და მოხმარების გადასაცემად. ეს **არ** არის ის გზა, რომლითაც კლიენტები ნაწილდებიან თქვენს კვანძებზე საკუთარ Tuist სერვერზე (იხილეთ [როგორ აღწევენ კლიენტები თქვენს კვანძებს](#routing)).

სრულად საკუთარი განლაგებისთვის, შექმენით **UUID კლიენტის ID** და შემთხვევითი საიდუმლო, შემდეგ კი იგივე წყვილი მოარგეთ Tuist სერვერს და თითოეულ Kura კვანძს:

```bash
KURA_CONTROL_PLANE_CLIENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
KURA_CONTROL_PLANE_CLIENT_SECRET="$(openssl rand -base64 32)"
```

დააყენეთ ეს მნიშვნელობები როგორც `KURA_CONTROL_PLANE_CLIENT_ID` და `KURA_CONTROL_PLANE_CLIENT_SECRET` Tuist სერვერის გარემოში, შემდეგ კი გამოიყენეთ იგივე მნიშვნელობები ქვემოთ მოცემულ Kura კონფიგურაციაში. რეგისტრაციის heartbeat-ები შეიცავს `KURA_TENANT_ID`, ანგარიშის მუდმივ ქეშის იდენტობას, რათა სერვერს შეეძლოს კვანძის სწორ ანგარიშთან მიბმა ანგარიშის სახელის გადაარქმევის შემდეგაც კი.

> [!WARNING]
> კლიენტის ID უნდა იყოს UUID პრეფიქსის გარეშე `kura_` . არა-UUID ID-ები იწვევს ტოკენის ინტროსპექციის შეცდომას HTTP `400`, მაშინაც კი, როცა მოწმობები ემთხვევა ორივე სერვისს.

თუ თქვენ უკავშირდებით ჰოსტინგირებულ `tuist.dev` სერვერს, ან თუ გსურთ ანგარიშზე მორგებული მოწმობა, რომლის როტაციაც UI-დან შეგიძლიათ, გახსენით ანგარიშის **ქეში** გვერდზე, აირჩიეთ **მოწმობის გენერაცია**, და დააკოპირეთ `client_id` პლუს ერთჯერადი `secret`. ჰოსტინგირებულ სერვერზე, საკუთარი კვანძის მოწმობის გენერაციას Enterprise გეგმა სჭირდება.

## აირჩიეთ მუდმივი tenant {#permanent-tenant}

`KURA_TENANT_ID` არის მუდმივი საცავი და peer იდენტობა, რომელიც საწყისად ანგარიშის ორიგინალური handle-დან მიღებული. ანგარიშისთვის, რომელსაც სახელი არასდროს გადაურქმევია, ის მიმდინარე handle-ს ემთხვევა. **შეინარჩუნეთ მისი საწყისი მნიშვნელობა ანგარიშის სახელის გადაწოდის შემდეგ**, მათ შორის, იმავე mesh-ში შემცვლელი ან სხვა კვანძის დამატებისას. მაგალითად, სახელის გადაწოდება `original` -ზე `renamed` ტოვებს `KURA_TENANT_ID=original` ყოველ კვანძზე. მისი შეცვლა ირჩევს ობიექტის გასაღების სხვა სივრცეს; ანგარიშის სახელის გადაწოდა არ ახდენს შენახული არტეფაქტების ან პირის იდენტობის მიგრაციას.

ავტორიზაციის მქონე კვანძმა ასევე უნდა შეიტყოს ახალი სახელი, წინააღმდეგ შემთხვევაში ის უარყოფს მოთხოვნებს ორივე სახელით. ანგარიშის სახელის გადაქვამდე წაიკითხეთ <.localized_link href="/guides/features/cache/self-hosting#authorize-requests">მოთხოვნების ავტორიზაცია</.localized_link>.

ქვემოთ მოცემულ მაგალითებში შეცვალეთ `<permanent-kura-tenant>` მუდმივი ტენანტით და არა ახალი სახელით. გამოიყენეთ ტენანტი უკვე არსებული, სწორად კონფიგურირებული კვანძიდან, ან რეგისტრაციისას დაბრუნებული `tenant_id`. Tuist სერვერის ოპერატორს შეუძლია შეამოწმოს ანგარიშის `kura_tenant_id` ველი მონაცემთა ბაზაში. არ გამოიყვანოთ ეს მნიშვნელობა გადაქვმული ანგარიშის URL-დან.

სწორი განშორების დონის control-plane credential-ით, რეგისტრაცია და პირების აღმოჩენა აბრუნებს **409 Conflict** შემდეგით `error: "tenant_mismatch"` და `expected_tenant_id` თუ კვანძი მოაწვდის მიმდინარე ან შენარჩუნებულ handle-ს, რომელიც განსხვავდება მისი მუდმივი tenant-ისგან. ისინი არ არეგისტრირებენ კვანძს და არ ახდენენ საცავის სხვა იდენტობის ფარულ ჩანაცვლებას. არასწორი credential-ები და უცნობი tenant-ები კვლავ აბრუნებენ **401 Unauthorized** tenant-ის გამჟღავნების გარეშე. თუ კვანძმა უკვე ჩაწერა მონაცემები სხვა tenant-ით, შეცვლამდე გადახედეთ მის კონფიგურაციასა და საცავის ისტორიას; შეცდომის პასუხი არ ასრულებს საცავის მიგრაციას.

## როგორ აღწევენ კლიენტები თქვენს კვანძებს {#routing}

დააკონფიგურირეთ ქეშის URL [ზემოთ](#cli-endpoint) , რომ დეველოპერების მანქანებმა და CI-მ მიაღწიონ თქვენს კვანძებს. დაშბორდში თითოეული კვანძის მისამართისა და მზადყოფნის შესატყობინებლად, დააყენეთ `KURA_REGISTRATION_URL` და `KURA_ADVERTISED_HTTP_URL` კვანძზე.

## Bridged კონფიგურაცია {#bridged-setup}

კვანძი რეგისტრირდება ჩატვირთვისას: ის ლოკალურად ქმნის გასაღების წყვილს (პირადი გასაღები არასდროს ტოვებს თქვენს ინფრასტრუქტურას), აგზავნის სერტიფიკატის ხელმოწერის მოთხოვნას და იღებს თავის ხელმოწერილ სერტიფიკატს, ანგარიშის CA-ს და მართვადი mesh-ის კარიბჭის მისამართს. **თქვენ არ გადმოგცემთ არანაირ TLS მასალას**. რეგისტრაცია მას ჩაწერს მიმაგრებულ ტომში.

```yaml
# docker-compose.yml
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"   # HTTP cache: your developers and CI point here
      - "7443:7443"   # mesh peer port
    environment:
      # Enroll and join the managed mesh
      KURA_ENROLL_ON_BOOT: "1"
      KURA_CONTROL_PLANE_URL: "https://tuist.dev"
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_TENANT_ID: "<permanent-kura-tenant>"

      # Report the node’s address and readiness to the dashboard
      KURA_REGISTRATION_URL: "https://tuist.dev/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"   # where your CLI/CI reach the cache
      KURA_NODE_URL: "https://kura.acme.internal:7443"         # this node's peer identity on your network
      KURA_REGION: "office"

      # Ports and storage. KURA_PORT serves both the HTTP cache API and REAPI
      # gRPC (h2c) on one listener. Enrollment writes the TLS files into
      # KURA_INTERNAL_TLS_* on first boot.
      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
      KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
      KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"

      # Authenticate the HTTP cache API. The Tuist hook ships in the image at
      # this path; it introspects each token against the control plane using the
      # control-plane client above, so only valid Tuist tokens for this account
      # can read or write. No JWT verifier secret is involved.
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.dev"
    volumes:
      - kura-tls:/tls            # empty; enrollment populates it
      - kura-data:/var/cache/kura
volumes:
  kura-tls: {}
  kura-data: {}
```

რასაც თქვენ გადმოგცემთ: control-plane კლიენტი, ორი მისამართი (`KURA_NODE_URL`, `KURA_ADVERTISED_HTTP_URL`) თქვენს ქსელში და ორი ცარიელი ჩაწერადი ტომი. ყველაფერი სხვა (გასაღების წყვილი, სერტიფიკატი, ანგარიშის CA და მართვადი mesh-ის მისამართი) ავტომატურად უზრუნველყოფილია ჩატვირთვისას.

## დამოუკიდებელი კონფიგურაცია {#standalone-setup}

მართვადი რეგიონის არარსებობის შემთხვევაში არ არსებობს Tuist-ის მიერ გაცემული mesh CA, ამიტომ რეგისტრაცია არ გამოიყენება (enroll endpoint აბრუნებს `503 ca_unavailable`). კვანძი იყენებს თქვენს Tuist სერვერს ტოკენით ავთენტიფიკაციისთვის, დაშბორდის რეგისტრაციის პულსაციისთვის და გამოყენების ანგარიშგებისთვის.

```yaml
# docker-compose.yml for a single node connected to a self-hosted Tuist server
services:
  kura:
    image: ghcr.io/tuist/kura:<version>
    restart: unless-stopped
    ports:
      - "4000:4000"
      - "7443:7443"
    environment:
      KURA_TENANT_ID: "<permanent-kura-tenant>"
      KURA_NODE_URL: "http://kura-1.acme.internal:7443"
      KURA_PEERS: ""   # single node: disable static peer discovery
      KURA_REGION: "office"

      # Authenticate cache requests against the self-hosted Tuist server.
      # Use the same values configured on the Tuist server, or a per-account
      # credential from the Cache page.
      KURA_CONTROL_PLANE_CLIENT_ID: "<client_id>"
      KURA_CONTROL_PLANE_CLIENT_SECRET: "<secret>"
      KURA_AUTH_ENABLED: "1"
      KURA_AUTH_TUIST_URL: "https://tuist.acme.internal"

      # Register the client-facing cache URL with the Tuist server.
      KURA_REGISTRATION_URL: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
      KURA_ADVERTISED_HTTP_URL: "https://kura.acme.internal"

      KURA_PORT: "4000"
      KURA_INTERNAL_PORT: "7443"
      KURA_DATA_DIR: "/var/cache/kura"
      KURA_TMP_DIR: "/var/cache/kura/tmp"
      KURA_OTEL_SERVICE_NAME: "kura-acme"
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT: "onprem"
    volumes:
      - kura-data:/var/cache/kura
volumes:
  kura-data: {}
```

ერთი კვანძისთვის, დატოვეთ პირის TLS დაუყენებელი და დააყენეთ `KURA_PEERS` ცარიელ სტრიქონზე. როდესაც `KURA_PEERS` დაუყენებელია, Kura ინიცირებას უკეთებს სტატიკურ პირების აღმოჩენას `KURA_NODE_URL` და პერიოდულად ამოწმებს იმ URL-ის `/_internal/status` endpoint-ს. პირის TLS-ის გამორთვისას, `KURA_NODE_URL` უნდა გამოიყენოს `http://` სქემას მაშინაც კი, როცა კვანძი ხელმისაწვდომია კერძო ქსელის სახელით.

`KURA_CONTROL_PLANE_URL` არ არის საჭირო ამ მაგალითში, რადგან ავტორიზაცია და გამოყენების მომხსენებელი ორივე იყენებს `KURA_AUTH_TUIST_URL` როგორც Tuist-ის საბაზისო URL-ს. `KURA_ADVERTISED_HTTP_URL` იდენტიფიცირებს კვანძის კლიენტზე ორიენტირებულ მისამართს დაშბორდში. დააყენეთ `TUIST_CACHE_ENDPOINTS=https://kura.acme.internal` Tuist სერვერზე, რათა CLI-მა გამოიყენოს ეს მისამართი ქეშის მოთხოვნებისთვის.

### Kubernetes Helm-ით {#standalone-helm}

თუ თქვენი საკუთარი Tuist სერვერი გაშვებულია Kubernetes-ზე, დააინსტალირეთ Kura დამოუკიდებელი Kura chart-ით და გაატარეთ იგივე control-plane პარამეტრები `extraEnv`. Tuist სერვერის chart-ი ამ Kura chart-ს subchart-ად არ აინსტალირებს.

პირველ რიგში, კონფიგურაცია გაუკეთეთ Tuist სერვერის chart-ს deployment-დონის Kura credential-ით:

```yaml
# tuist-values.yaml
server:
  extraEnv:
    - name: KURA_CONTROL_PLANE_CLIENT_ID
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-id
    - name: KURA_CONTROL_PLANE_CLIENT_SECRET
      valueFrom:
        secretKeyRef:
          name: kura-control-plane
          key: client-secret
```

შემდეგ დააინსტალირეთ Kura იმავე namespace-ში იმავე Secret-ით:

```yaml
# kura-values.yaml
replicaCount: 1

config:
  tenantId: "<permanent-kura-tenant>"
  region: "office"

ingress:
  enabled: true
  className: nginx
  hosts:
    - host: kura.acme.internal
      paths:
        - path: /
          pathType: Prefix
  tls:
    - hosts:
        - kura.acme.internal
      secretName: kura-tls

extraEnv:
  - name: KURA_CONTROL_PLANE_CLIENT_ID
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-id
  - name: KURA_CONTROL_PLANE_CLIENT_SECRET
    valueFrom:
      secretKeyRef:
        name: kura-control-plane
        key: client-secret
  - name: KURA_AUTH_ENABLED
    value: "1"
  - name: KURA_AUTH_TUIST_URL
    value: "https://tuist.acme.internal"
  - name: KURA_REGISTRATION_URL
    value: "https://tuist.acme.internal/_internal/kura/mesh/registrations"
  - name: KURA_ADVERTISED_HTTP_URL
    value: "https://kura.acme.internal"
```

```bash
kubectl create namespace tuist
kubectl -n tuist create secret generic kura-control-plane \
  --from-literal=client-id="<client_id>" \
  --from-literal=client-secret="<secret>"

helm upgrade --install kura oci://ghcr.io/tuist/charts/kura \
  --namespace tuist \
  -f kura-values.yaml
```

თუ Kura გაშვებულია Tuist სერვერისგან განსხვავებულ namespace-ში, შექმენით ან დაასინქრონეთ `kura-control-plane` Secret ორივე namespace-ში.

დატოვეთ `extension.enabled` unset, როდესაც იყენებთ image-ში ჩაშენებულ Tuist hook-ს; ეს chart-ის მნიშვნელობა განკუთვნილია ConfigMap-იდან მორგებული hook-ის მონტირებისთვის. chart-ი რენდერს უკეთებს `KURA_NODE_URL`, `KURA_PEERS`, headless სერვისს, persistence-ს და probes-ს თქვენთვის. როდესაც `replicaCount: 1`, გენერირებული peer URL არის pod-ის საკუთარი სტაბილური DNS სახელი, ასე რომ ის ხელმისაწვდომი რჩება კლასტერის შიგნით და არ იწვევს ზემოთ აღწერილ ერთი კვანძის გაფრთხილებას. მრავალი replica-სთვის, chart-ი აგენერირებს peer სიას StatefulSet DNS-იდან; ჩართეთ `peerTls` და მიუთითეთ TLS Secret, როდესაც გსურთ mTLS შიდა peer სივრცეში.

ერთზე მეტი დამოუკიდებელი კვანძის გასაშვებად, დაამატეთ თქვენი **საკუთარი peer TLS** მონტირებული `/tls` (CA პლუს თითოეული კვანძისთვის ერთი leaf სერტიფიკატი და გასაღები, CA-ის გაზიარებით, რათა კვანძები ერთმანეთს ენდონ), გადაერთეთ `KURA_NODE_URL` -ზე `https://...:<KURA_INTERNAL_PORT>`, და დაამატეთ `KURA_PEERS`:

```yaml
environment:
  KURA_NODE_URL: "https://kura-1.acme.internal:7443"
  KURA_PEERS: "https://kura-2.acme.internal:7443,https://kura-3.acme.internal:7443"
  KURA_INTERNAL_TLS_CA_CERT_PATH: "/tls/ca.pem"
  KURA_INTERNAL_TLS_CERT_PATH: "/tls/tls.crt"
  KURA_INTERNAL_TLS_KEY_PATH: "/tls/tls.key"
volumes:
  - ./tls:/tls:ro
```

## რას მოითხოვს თითოეული ტოპოლოგია {#requirements-summary}

| თქვენ უზრუნველყოფთ | Bridged | Standalone |
|---|---|---|
| Control-plane კლიენტი (`client_id` / `secret`) | დიახ | დიახ |
| `KURA_NODE_URL` | დიახ | დიახ |
| `KURA_ADVERTISED_HTTP_URL` | დიახ | დაშბორდში რეგისტრაციისთვის; მარშრუტიზაცია ცალკეა (იხილეთ ქვემოთ) |
| CLI-ზე მარშრუტიზაცია | ავტომატური (რეგისტრაცია) | ავტომატური მზა რეგისტრაციის heartbeat-სიგნალებიდან |
| მონაცემები + დროებითი მოცულობა | დიახ | დიახ |
| `KURA_ENROLL_ON_BOOT` | დიახ | არა (დააბრუნებდა `ca_unavailable`) |
| Peer TLS (`/tls` CA + ფოთლი) | არა, რეგისტრაცია მას წერს | მხოლოდ მრავალკვანძოვანი ქსელისთვის |
| `KURA_PEERS` (peer-ების სია) | არა, რეგისტრაცია gateway-ს აინიციალებს | ცარიელი ერთი კვანძისთვის; peer URL-ები ერთზე მეტი კვანძისთვის |

## აუცილებელი კონფიგურაცია {#required-config}

ეს ცვლადები ყველა კვანძს აკონფიგურირებს, ტოპოლოგიის მიუხედავად (peer TLS გამონაკლისია, როგორც ქვემოთაა აღნიშნული):

| ცვლადი | აღწერა |
|---|---|
| `KURA_TENANT_ID` | თქვენი ანგარიშის მუდმივი Kura tenant. ანგარიშის სახელის გადაქვმის შემდეგ შეინარჩუნეთ მისი საწყისი მნიშვნელობა; იხილეთ [აირჩიეთ მუდმივი tenant](#permanent-tenant). |
| `KURA_NODE_URL` | ამ კვანძის peer URL თქვენს ქსელში. |
| `KURA_PEERS` | სტატიკური peer აღმოჩენის სია. დააყენეთ ცარიელ სტრიქონად ერთი იზოლირებული კვანძისთვის; დააყენეთ ხელმისაწვდომი peer URL-ები მრავალკვანძოვანი ქსელისთვის. |
| `KURA_REGION` | რეგიონის თავისუფალი ფორმის ლეიბლი (მაგ. `office`, `ci`). |
| `KURA_PORT` / `KURA_INTERNAL_PORT` | ქეშის პორტი (HTTP ქეშის API და REAPI gRPC ერთ listener-ზე) და mesh peer პორტი (`4000` / `7443`). |
| `KURA_DATA_DIR` / `KURA_TMP_DIR` | დისკზე არტეფაქტების საცავი და scratch დირექტორია. |
| `KURA_INTERNAL_TLS_CA_CERT_PATH` / `KURA_INTERNAL_TLS_CERT_PATH` / `KURA_INTERNAL_TLS_KEY_PATH` | Peer TLS ფაილები. იწერება რეგისტრაციის (bridged) მიერ ან მოწოდებულია თქვენს მიერ (მრავალკვანძოვანი იზოლირებული). არ არის საჭირო ერთი კვანძისთვის; გამოტოვეთ ისინი და გამოიყენეთ `http://` `KURA_NODE_URL`. |
| `KURA_OTEL_SERVICE_NAME` / `KURA_OTEL_DEPLOYMENT_ENVIRONMENT` | სერვისის სახელი და გარემოს ლეიბლი ტელემეტრიისთვის. |

Bridged კვანძები დამატებით აყენებენ `KURA_ENROLL_ON_BOOT`, `KURA_CONTROL_PLANE_URL`, და control-plane კლიენტის ავტორიზაციის მონაცემებს. `KURA_REGISTRATION_URL` და `KURA_ADVERTISED_HTTP_URL` დაარეგისტრირეთ კვანძი, რათა ის გამოჩნდეს **ქეში** გვერდზე და რათა Kura-ჩართულმა CLI კლიენტებმა შეძლონ მასზე მარშრუტირება (იხილეთ [როგორ აღწევენ კლიენტები თქვენს კვანძებს](#routing)).

## შენახვა და გამოდევნა {#storage}

კვანძი ინახავს არტეფაქტებს `KURA_DATA_DIR` CAS შენახვის ბიუჯეტის ფარგლებში, რომლის დაყენებაც შეგიძლიათ არასავალდებულო ცვლადით:

| ცვლადი | აღწერა |
|---|---|
| `KURA_CAS_CAPACITY_BYTES` | კვანძის CAS შენახვის ბიუჯეტი ბაიტებში. უნდა იყოს დადებითი მთელი რიცხვი. როცა არ არის დაყენებული, ბიუჯეტი არის 50% იმ ფაილური სისტემის ზომისა, რომელიც შეიცავს `KURA_DATA_DIR`. |

დააყენებთ თუ არა, ბიუჯეტი შეზღუდულია 80%-ით იმ ფაილური სისტემისა, რომელიც შეიცავს `KURA_DATA_DIR`, რათა როტაციამ, რომელიც წერს ახალ სეგმენტს უძველესის გამოდევნამდე, ვერ შეავსოს დისკი. ბიუჯეტი მრგვალდება მთლიან 512 MiB სეგმენტებამდე, მინიმუმ 2.5 GiB-ით. კვანძი ლოგავს გამოთვლილ ბიუჯეტს გაშვებისას (`resolved CAS segment ring limits`).

გამოდევნა ავტომატურია. არტეფაქტები ინახება სეგმენტების რგოლში და ბიუჯეტის მიღწევისთანავე უძველესი სეგმენტი გამოიდევნება. უფრო ძველი სეგმენტებიდან წაკითხული არტეფაქტები გადადიან მიმდინარე სეგმენტში, რის გამოც ხშირად გამოყენებული არტეფაქტები ინახება და გამოდევნის მექანიზმი უახლოვდება least-recently-used პრინციპს.

მოათავსეთ `KURA_DATA_DIR` ცალკეულ volume-ზე. როგორც ნაგულისხმევი ბიუჯეტი, ასევე ზედა ზღვარი არის ფაილური სისტემის მთლიანი ზომის პროცენტი და არა მისი თავისუფალი სივრცე, ამიტომ იგივე ფაილურ სისტემაზე სხვა მონაცემებმა შეიძლება დატოვოს ნაკლები ადგილი, ვიდრე ბიუჯეტი ვარაუდობს.

## ქეშის მოთხოვნების ავთენტიფიკაცია {#cache-auth}

ნაგულისხმევად, კვანძი თავის HTTP ქეშის API-ს ემსახურება ნებისმიერს, ვისაც შეუძლია მასთან წვდომა თქვენს ქსელში. იმისათვის, რომ მომხმარებლებმა წარადგინონ მოქმედი Tuist ტოკენი, რათა მხოლოდ თქვენი ორგანიზაციის ავტორიზებულ წევრებს შეეძლოთ წაკითხვა და ჩაწერა, მიუთითეთ კვანძი თქვენს Tuist სერვერზე. ზემოთ მოცემული დამოუკიდებელი ინსტალაცია სწორედ ამას აკეთებს. კვანძი, რომელსაც არ აქვს ქვემოთ ჩამოთვლილი არცერთი ცვლადი, უარყოფს `tuist clean --remote`-ს, რადგან ვერ ადგენს, ვინ ითხოვს, ხოლო მომდევნო ვერსიაში ის საერთოდ არ გაეშვება. თუ თქვენი ქსელი უკვე აკონტროლებს ვის შეუძლია კვანძთან წვდომა და გსურთ, რომ ის ღია იყოს, დააყენეთ `KURA_AUTH_ENABLED=false` და დატოვეთ `KURA_AUTH_TUIST_URL` დაუყენებელი. ამის შემდეგ, ნებისმიერს, ვისაც კვანძთან წვდომა აქვს, შეეძლება ქეშის გასუფთავებაც.

| ცვლადი | მნიშვნელობა |
|---|---|
| `KURA_AUTH_ENABLED` | `1` |
| `KURA_AUTH_TUIST_URL` | თქვენი Tuist სერვერის URL |

ავტორიზაცია იყენებს მართვის სიბრტყის კლიენტს, რომელიც უკვე დააყენეთ (`KURA_CONTROL_PLANE_CLIENT_ID` / `KURA_CONTROL_PLANE_CLIENT_SECRET`) ტოკენების ინტროსპექციისთვის, ამიტომ დამატებითი მოთხოვნა არ არის საჭირო. საკუთარი ჰოსტინგის კვანძი ასრულებს **მხოლოდ ინტროსპექციას**: ის არასდროს ინახავს სიმეტრიულ Guardian JWT ვერიფიკატორის საიდუმლოებას, რომელსაც შეუძლია ტოკენების ჩამოყალიბება ნებისმიერი მომხმარებლისთვის და არასდროს გაზიარდება, ამიტომ ყოველი მოთხოვნა ავტორიზდება თქვენი სერვერის მიერ. კვანძი, რომელსაც არ შეუძლია მასთან წვდომა, უარყოფს მოთხოვნას მომსახურების ნაცვლად და არ არსებობს პარამეტრი, რომელიც ამას შეცვლის. Tuist-ის მიერ მართული კვანძები იგივე ავტორიზაციას იყენებენ; ერთადერთი განსხვავება ის არის, რომ ისინი ასევე ინახავენ ვერიფიკაციის გასაღებს, რაც საშუალებას აძლევთ მათ, მოაგვარიონ მოთხოვნების უმეტესობა მხოლოდ ტოკენით.

## ქსელი {#networking}

კვანძი ამყარებს **გამავალ** კავშირებს იმის მიხედვით, თუ რომელ ინტეგრაციებს ჩართავთ:

- თქვენს Tuist სერვერთან ტოკენების ინტროსპექციისთვის (`KURA_AUTH_TUIST_URL`), რეგისტრაციის პულსაციისთვის (`KURA_REGISTRATION_URL`), გამოყენებისთვის (`KURA_CONTROL_PLANE_URL` ან `KURA_AUTH_TUIST_URL`) და ხიდოვან ტოპოლოგიაში ჩართვისთვის, და
- ხიდოვან ტოპოლოგიაში, მართული mesh-ის peer gateway-სთან, რეპლიკაციისთვის.

თქვენს დეველოპერებსა და CI-ს აქვთ წვდომა კვანძის `KURA_ADVERTISED_HTTP_URL` (და, მრავალკვანძოვანი mesh-ის შემთხვევაში, კვანძები ერთმანეთს peer პორტის საშუალებით წვდებიან). ეს მისამართები საჭიროა იყოს ხელმისაწვდომი **თქვენს ქსელში**. მათი საჯარო ინტერნეტისთვის გახსნა საჭირო არ არის.

## მუშაობის პრინციპი {#behavior}

- **ხიდოვანი.** ჩართვისას კვანძი რეგისტრირდება, იღებს მართული mesh-ის სრულ ქეშს და ხდება ring-ის მომსახურე წევრი. საწყისი ჩამოტვირთვა ხდება ერთხელ და WAN-ის საშუალებით შეიძლება დიდხანს გაგრძელდეს, თქვენი ქეშის მოცულობის მიხედვით. ამის შემდეგ, კვანძზე ჩაწერილი ცვლილებები უწყვეტად ვრცელდება მართულ mesh-ში. ახალი არტეფაქტები, რომლებიც იწერება მართულ mesh-ში სხვაგან კვანძის შეერთების შემდეგ, ჯერ არ ვრცელდება უწყვეტად მასზე (ეს დაგეგმილი გაუმჯობესებაა), ამიტომ შეერთებისას ჩამოტვირთული მონაცემები განიხილეთ როგორც სნეპშოტი და არა როგორც ცოცხალი სარკე.
- **დამოუკიდებელი.** კვანძ(ებ)ი მუშაობს როგორც იზოლირებული mesh თქვენს ინფრასტრუქტურაში. რეპლიკაცია, თუ არსებობს, ხდება მხოლოდ თქვენს საკუთარ კვანძებს შორის. კონფიგურაციისას, Tuist-ის როლი შემოიფარგლება მართვის სიბრტყით: dashboard-ის ხილვადობა, ქეშის endpoint-ების ანონსირება, გამოყენების აღრიცხვა და ტოკენების ინტროსპექცია. ის არასდროს ახდენს თქვენი კვანძების მომზადებას, განახლებას, მათთან პირინგს ან მათში ჩაწვდომას.

## შემოწმება {#verify}

```bash
curl --fail-with-body http://localhost:4000/ready   # 200 once the node has joined and is serving
curl --fail-with-body http://localhost:4000/up      # liveness + mesh membership
```

ხიდოვანი კვანძი აბრუნებს `state: joining` სანამ ის იღებს mesh-ს და `state: serving` როცა ის დაეწევა. თქვენი კვანძი ასევე ჩანდება **რეგისტრირებული კვანძები** ანგარიშის **ქეში** გვერდზე, რეგისტრაციის პულსაციის დაწყების შემდეგ.

დისტანციური ქეშინგის შესამოწმებლად, გაუშვით `tuist cache` არაქეშირებული, ქეშირებადი სამიზნეებისთვის და დაადასტურეთ წარმატებული ატვირთვები Kura-ის ლოგებში. მხოლოდ ნულოვანი გასვლის სტატუსი არ ადასტურებს, რომ არტეფაქტები შეინახა.

## განახლება {#upgrading}

```bash
docker compose pull
docker compose up -d
```

კვანძები ისეა შექმნილი, რომ იმუშაონ გვერდიგვერდ ერთი ვერსიის სხვაობით, ამიტომ მრავალ კვანძზე ეტაპობრივი განახლება უსაფრთხოა.
