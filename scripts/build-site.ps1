# scripts/build-site.ps1 — Manifest-driven static site generator for The Proof Foundry.
#
# Authored release authority: release-truth.json -> shared deterministic projection.
# Site presentation: site-manifest.json. Public manifest is a derived v1 compatibility input.
# Shared chrome:    partials/*.html
# Page content:     root *.html files (templates with markers + tokens)
# Output:           public/  (GENERATED — never hand-edit)
#
# Usage:  ./scripts/build-site.ps1
#         ./scripts/build-site.ps1 -ValidateOnly
#
# Markers understood in templates:
#   <!-- @page <id> -->            declares page identity (sets nav active state)
#   <!-- @product <slug> -->       binds this product page to a manifest entry
#   <!-- @include header -->       injects partials/header.html (nav resolved)
#   <!-- @include footer -->       injects partials/footer.html (products resolved)
#   <!-- @products -->             emits one product-card per visible product
#   {{product.<field>}}            bound product fields + computed blocks
#   {{brand}} {{tagline}} {{positioning}}
#
# Computed product tokens:
#   {{product.statusLabel}}   display label from stateLabels[state]
#   {{product.versionLabel}}  "vX.Y.Z" or ""
#   {{product.meta}}          "vX.Y.Z · Platform" or "Platform"
#   {{product.proofStrip}}    full release-status/proof strip (cannot drift from cards)
#   {{product.downloadBlock}} primary CTA (download button or muted "coming soon")
#   {{product.hashBlock}}     SHA-256 code block, or empty
#   {{product.releaseNoteBlock}}  note paragraph, or empty

[CmdletBinding()]
param(
  [switch]$PreviewHeroEmblem,
  [switch]$ValidateOnly,
  # Build/validate against an alternate manifest and/or output directory. Lets the
  # invariant tests exercise fixture data without ever writing to the canonical
  # site-manifest.json or the real public/ tree.
  [string]$ManifestPath,
  [string]$OutDir,
  # Explicit presentation-only preview. Preview modules are never included in
  # the production registry, catalog, truth, sitemap, or public routes.
  [string]$PreviewProductId,
  # Alternate products/ module directory (fixtures exercise registry controls
  # — extra/hidden/colliding modules — without touching the canonical tree).
  [string]$ProductsDir,
  # Deterministic source-identity overrides for the public truth outputs. When
  # unset, identity is derived from Git (HEAD commit/tree/commit timestamp +
  # worktree-dirty flag). Tests pass explicit values so fixture builds are
  # byte-reproducible regardless of the surrounding repository state.
  [string]$TruthCommit,
  [string]$TruthTree,
  [string]$TruthCommittedAt,
  # Alternate public-state transport: a JSON document shaped like the future
  # public API response ({ products: [...] }). When set, product state flows
  # through New-FixtureApiProductStateSource instead of the manifest — the
  # adapter seam tests exercise, and the shape a real API source will take.
  [string]$StateSourcePath,
  [switch]$SharedReleaseTruthPreview,
  # Explicit local review only; no release-fact or signed-catalog adoption.
  [switch]$PortfolioReview
)

$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$root = (Resolve-Path "$PSScriptRoot/..").Path
. (Join-Path $PSScriptRoot 'foundry-presentation.ps1')
# H13: module registry directory — overridable so fixtures can exercise
# registry controls without mutating the canonical products/ tree.
$script:productsDir = if ($ProductsDir) { (Resolve-Path $ProductsDir).Path } else { Join-Path $root 'products' }
Set-Location $root

$manifestPath = if ($ManifestPath) { (Resolve-Path $ManifestPath).Path } else { Join-Path $root 'site-manifest.json' }
$partialsDir  = Join-Path $root 'partials'
$publicDir    = if ($OutDir) { $OutDir } else { Join-Path $root 'public' }

$script:portfolioReviewSlots = $null
if ($PortfolioReview) {
  if (-not $OutDir -or $PSBoundParameters.ContainsKey('ManifestPath') -or $StateSourcePath -or $PreviewProductId -or $PSBoundParameters.ContainsKey('ProductsDir') -or $SharedReleaseTruthPreview -or $TruthCommit -or $TruthTree -or $TruthCommittedAt) {
    throw 'Portfolio review requires an explicit new output directory and the unchanged canonical source inputs.'
  }
  $reviewOutput = [IO.Path]::GetFullPath($publicDir)
  if (Test-Path -LiteralPath $reviewOutput) { throw 'Portfolio review output must not exist; no cleanup or replacement is permitted.' }
  $reviewAncestor = [IO.DirectoryInfo]::new($reviewOutput).Parent
  while ($null -ne $reviewAncestor) {
    if (Test-Path -LiteralPath (Join-Path $reviewAncestor.FullName '.git')) { throw 'Portfolio review output must be outside Git repositories.' }
    if ((Test-Path -LiteralPath $reviewAncestor.FullName) -and ((Get-Item -LiteralPath $reviewAncestor.FullName).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
      throw 'Portfolio review output ancestry must not traverse a reparse point.'
    }
    $reviewAncestor = $reviewAncestor.Parent
  }
  $publicDir = $reviewOutput
  $portfolioConsoleEncoding = [Console]::OutputEncoding
  $portfolioOutputEncoding = $OutputEncoding
  try {
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $portfolioJson = & node (Join-Path $root 'scripts/portfolio-review.cjs')
    $portfolioExit = $LASTEXITCODE
  } finally {
    [Console]::OutputEncoding = $portfolioConsoleEncoding
    $OutputEncoding = $portfolioOutputEncoding
  }
  if ($portfolioExit -ne 0) { throw 'Review adapter refused input; no generated output was touched.' }
  $script:portfolioReviewSlots = ($portfolioJson -join [Environment]::NewLine) | ConvertFrom-Json -Depth 100
  if ($script:portfolioReviewSlots.schema -ne 'pf.portfolio-review-slots/v1') { throw 'Unknown review markup contract.' }
}

# The editorial directory is a source feature, independent of review-only robots headers.
# It changes presentation only; release truth is validated by the existing adapter.
if (-not $script:portfolioReviewSlots -and (Test-Path -LiteralPath (Join-Path $root 'site-editorial.json'))) {
  $savedConsoleEncoding = [Console]::OutputEncoding
  $savedOutputEncoding = $OutputEncoding
  try {
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $directoryJson = & node (Join-Path $root 'scripts/portfolio-review.cjs')
    if ($LASTEXITCODE -ne 0) { throw 'Editorial directory inputs failed validation.' }
    $script:portfolioReviewSlots = ($directoryJson -join [Environment]::NewLine) | ConvertFrom-Json -Depth 100
  } finally { [Console]::OutputEncoding = $savedConsoleEncoding; $OutputEncoding = $savedOutputEncoding }
}

if (-not (Test-Path $manifestPath)) { throw "site-manifest.json not found at $manifestPath" }
# -Encoding UTF8 is mandatory: site-manifest.json is UTF-8 and contains non-ASCII
# punctuation (middle dot U+00B7, em dash U+2014). Without it, Get-Content falls
# back to the platform default (Windows-1252 on Windows PowerShell), which
# decodes those bytes as mojibake (Â·, â€") into every generated page.
$manifest = Get-Content $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$script:sharedReleaseTruth = $null
if ($manifest.releaseFactsSource) {
  if ($PSBoundParameters.ContainsKey('ManifestPath') -or $StateSourcePath -or $PreviewProductId -or $PSBoundParameters.ContainsKey('ProductsDir')) { throw 'Shared authored truth cannot substitute a manifest, transport or product registry.' }
  # Native stdout decoding must be explicit: a C locale can otherwise turn
  # UTF-8 source wording into OEM-codepage mojibake before JSON is parsed.
  $previousConsoleEncoding = [Console]::OutputEncoding
  $previousOutputEncoding = $OutputEncoding
  try {
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $adapterJson = & node (Join-Path $root 'scripts/shared-release-truth.cjs')
    $adapterExitCode = $LASTEXITCODE
  } finally {
    [Console]::OutputEncoding = $previousConsoleEncoding
    $OutputEncoding = $previousOutputEncoding
  }
  if ($adapterExitCode -ne 0) { throw 'Shared release truth projection failed; no output is published.' }
  $script:sharedReleaseTruth = ($adapterJson -join "`n") | ConvertFrom-Json -Depth 100
  $manifest = $script:sharedReleaseTruth.manifest
}

# ─────────────────────────────────────────────────────────────────────────────
# Validation
# ─────────────────────────────────────────────────────────────────────────────
$allowedStates = @('pilot','available','frozen','testing','proof','coming','withdrawn')
$statesRequiringDownload = @('pilot','available','frozen')
$allowedProductStatuses = @('PUBLIC_RELEASE','RELEASE_CANDIDATE','ACTIVE_PROOF','HOLD','FROZEN','RESEARCH','ROADMAP_DIRECTION','UNRELEASED','WITHDRAWN')
$allowedReleaseStatuses = @('PUBLIC_RELEASE','RELEASE_CANDIDATE','ACTIVE_PROOF','HOLD','FROZEN','RESEARCH','ROADMAP_DIRECTION','UNRELEASED','WITHDRAWN')
$allowedVerificationStatuses = @('VERIFIED','PENDING','NOT_PUBLISHED','NOT_VERIFIED')
$allowedVerificationTypes = @('ARTIFACT_HASH_PUBLISHED','ARTIFACT_HASH_VERIFIED','ARTIFACT_CUSTODY','RUNTIME_VALIDATION','REALITY_GATE','PUBLIC_DOWNLOAD','CODE_SIGNING','RELEASE_AUTHORIZATION','PUBLICATION_STATUS')
$allowedSigningStatuses = @('UNSIGNED','DEBUG_SIGNED','PRODUCTION_SIGNED','NOT_APPLICABLE')
# K5: what backs an evidence-gated check. Only a published, self-consistent
# receipt reads VERIFIED; an unknown or missing class reads PENDING.
$evidenceGatedDimensions = @('ARTIFACT_CUSTODY','RUNTIME_VALIDATION','REALITY_GATE')
$evidenceClassStates = @{ 'PUBLISHED_RECEIPT' = 'VERIFIED'; 'MANIFEST_ONLY' = 'NOT_PUBLISHED'; 'OWNER_STAMPED_UNPUBLISHED' = 'NOT_PUBLISHED'; 'ID_ONLY' = 'NOT_PUBLISHED'; 'RECEIPT_SCOPE_UNASSESSED' = 'PENDING'; 'NONE' = 'PENDING' }
$requiredStateWords = @('releaseReportChip','releaseReportPassing','releaseReportWithdrawn','releaseReportDate','releaseReportStamp','artifactVerifiedStamp','candidatePill','withdrawnVersionCell','withdrawnChecks','withdrawnHomeStatus')
$errors = @()

function StateLabel($state) {
  return $manifest.stateLabels.$state
}
function StateWord([string]$key) {
  $v = if ($manifest.labels -and $manifest.labels.PSObject.Properties[$key]) { [string]$manifest.labels.$key } else { '' }
  if ([string]::IsNullOrWhiteSpace($v)) { throw "site-manifest.json labels.$key is required" }
  return $v
}

$seenIds = @{}
$seenRoutes = @{}
foreach ($p in $manifest.products) {
  $tag = "[$($p.id)]"
  if ([string]::IsNullOrWhiteSpace($p.id)) { $errors += "$tag missing id"; continue }
  if ($seenIds.ContainsKey($p.id)) { $errors += "duplicate product id: $($p.id)" }
  $seenIds[$p.id] = $true

  if ([string]::IsNullOrWhiteSpace($p.name)) { $errors += "$tag missing name" }
  if ([string]::IsNullOrWhiteSpace($p.route)) { $errors += "$tag missing route" }
  else {
    if ($seenRoutes.ContainsKey($p.route)) { $errors += "duplicate route: $($p.route) (id $($p.id))" }
    $seenRoutes[$p.route] = $true
  }

  if (-not ($allowedStates -contains $p.state)) {
    $errors += "$tag unknown state '$($p.state)'. Allowed: $($allowedStates -join ', ')"
  }

  if ($p.visible) {
    if ([string]::IsNullOrWhiteSpace($p.summary)) { $errors += "$tag visible product missing summary" }
    if ([string]::IsNullOrWhiteSpace($p.cta))     { $errors += "$tag visible product missing cta" }
  }

  # Presentation block. These fields drive the homepage card, which is the first
  # and often only thing a visitor reads about a product, so they are validated
  # with the same seriousness as release data rather than treated as decoration.
  if ($p.visible) {
    if (-not $p.presentation) {
      $errors += "$tag visible product missing presentation block (valueLine, cardImage, cardImageAlt, cardCta)"
    } else {
      $pr = $p.presentation
      if ([string]::IsNullOrWhiteSpace($pr.valueLine)) {
        $errors += "$tag presentation.valueLine is empty; the card would render without a value proposition"
      } elseif ($pr.valueLine.Length -gt 150) {
        $errors += "$tag presentation.valueLine is $($pr.valueLine.Length) chars; keep it under 150 so the card stays a card"
      }
      if ([string]::IsNullOrWhiteSpace($pr.cardCta)) {
        $errors += "$tag presentation.cardCta is empty"
      }
      # A card image is a claim that this software exists and looks like this. A
      # broken path would publish an empty frame, so the file must be present.
      if ([string]::IsNullOrWhiteSpace($pr.cardImage)) {
        $errors += "$tag presentation.cardImage is empty; every visible product card shows real product imagery"
      } else {
        if ($pr.cardImage -notlike '/assets/*') {
          $errors += "$tag presentation.cardImage must be a site-absolute /assets/ path: $($pr.cardImage)"
        }
        $imgRel  = $pr.cardImage.TrimStart('/')
        $imgFile = Join-Path $root ($imgRel -replace '/', [IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path $imgFile)) {
          $errors += "$tag presentation.cardImage does not exist in the repository: $($pr.cardImage)"
        }
        if ([string]::IsNullOrWhiteSpace($pr.cardImageAlt)) {
          $errors += "$tag presentation.cardImage is set but cardImageAlt is empty; a product screenshot carries meaning and needs a description"
        }
      }
      # A card CTA that says Download/Get must be backed by an actual artifact.
      # This is the card-level equivalent of the existing cta/downloadUrl rule and
      # exists because the card is where a visitor decides whether to trust us.
      if (($pr.cardCta -like 'Download*' -or $pr.cardCta -like 'Get *') -and [string]::IsNullOrWhiteSpace($p.downloadUrl)) {
        $errors += "$tag presentation.cardCta '$($pr.cardCta)' promises a download but downloadUrl is empty"
      }
      if ($pr.cardCta -match '(?i)release candidate' -and $p.release.releaseStatus -ne 'RELEASE_CANDIDATE') {
        $errors += "$tag presentation.cardCta '$($pr.cardCta)' offers a release candidate but releaseStatus is $($p.release.releaseStatus)"
      }
      if ($pr.PSObject.Properties['evidenceClass']) {
        foreach ($ec in @($pr.evidenceClass.PSObject.Properties)) {
          if ($evidenceGatedDimensions -notcontains $ec.Name) { $errors += "$tag presentation.evidenceClass.$($ec.Name) is not an evidence-gated verification dimension" }
          if (-not $evidenceClassStates.ContainsKey([string]$ec.Value)) { $errors += "$tag presentation.evidenceClass.$($ec.Name) '$($ec.Value)' is not a known evidence class" }
          if (@('PUBLISHED_RECEIPT','MANIFEST_ONLY','OWNER_STAMPED_UNPUBLISHED','RECEIPT_SCOPE_UNASSESSED') -contains [string]$ec.Value -and [string]$p.verification.receiptUrl -notlike 'https://*') { $errors += "$tag presentation.evidenceClass.$($ec.Name) '$($ec.Value)' needs a published https verification.receiptUrl" }
          if ([string]$ec.Value -eq 'ID_ONLY' -and [string]::IsNullOrWhiteSpace([string]$p.verification.receiptId)) { $errors += "$tag presentation.evidenceClass.$($ec.Name) 'ID_ONLY' needs a verification.receiptId" }
        }
      }
      # Recorded files this site withholds are named by artifacts[] index. The
      # offered download can never be withheld. Range is enforced when the proof
      # registry is generated, so a dangling template token still fails first (T13).
      if ($pr.PSObject.Properties['unofferedArtifacts']) {
        $uo = @($pr.unofferedArtifacts)
        if (@($uo | Where-Object { -not ($_ -is [int] -or $_ -is [long]) -or [long]$_ -lt 0 }).Count -gt 0 -or @($uo | Select-Object -Unique).Count -ne $uo.Count) {
          $errors += "$tag presentation.unofferedArtifacts must be distinct non-negative artifact indexes; got [$($uo -join ', ')]"
        } else {
          foreach ($ui in $uo) {
            $ua = if ([long]$ui -lt @($p.artifacts).Count) { @($p.artifacts)[[int]$ui] } else { $null }
            if ($ua -and $ua.downloadUrl -and $ua.downloadUrl -eq $p.downloadUrl) { $errors += "$tag presentation.unofferedArtifacts lists artifact [$ui], which is the download this site offers" }
          }
        }
      }
    }
  }

  # Internal route (starts with /) must have a product module products/{id}/module.json
  # (H13: generic renderer + module replaced per-product {id}.html templates)
  if ($p.route -like '/*') {
    $src = Join-Path $script:productsDir "$($p.id)\module.json"
    if (-not (Test-Path $src)) { $errors += "$tag internal route $($p.route) but no module products/$($p.id)/module.json" }
  }

  # Released states must have a download URL
  if ($statesRequiringDownload -contains $p.state) {
    if ([string]::IsNullOrWhiteSpace($p.downloadUrl)) {
      $errors += "$tag state '$($p.state)' requires downloadUrl"
    }
  }

  # Version format if present
  if (-not [string]::IsNullOrWhiteSpace($p.version)) {
    if ($p.version -notmatch '^\d+\.\d+\.\d+$') {
      $errors += "$tag malformed version '$($p.version)' (expected X.Y.Z)"
    }
  }

  # Canonical release schema invariants
  if ($p.release) {
    if (-not $allowedProductStatuses -contains $p.productStatus) {
      $errors += "$tag unknown productStatus '$($p.productStatus)'. Allowed: $($allowedProductStatuses -join ', ')"
    }
    if (-not $allowedReleaseStatuses -contains $p.release.releaseStatus) {
      $errors += "$tag unknown release.releaseStatus '$($p.release.releaseStatus)'. Allowed: $($allowedReleaseStatuses -join ', ')"
    }
    if ($p.release.publicVersion -and $p.release.publicVersion -notmatch '^\d+\.\d+\.\d+$') {
      $errors += "$tag malformed release.publicVersion '$($p.release.publicVersion)'"
    }
    if ($p.release.candidateVersion -and $p.release.candidateVersion -notmatch '^\d+\.\d+\.\d+(-[a-zA-Z0-9._]+)?$') {
      $errors += "$tag malformed release.candidateVersion '$($p.release.candidateVersion)'"
    }
    if ($p.release.companionPublicVersion -and $p.release.companionPublicVersion -notmatch '^\d+\.\d+\.\d+$') {
      $errors += "$tag malformed release.companionPublicVersion '$($p.release.companionPublicVersion)'"
    }
    if ($p.release.publishedAt -and $p.release.publishedAt -notmatch '^\d{4}-\d{2}-\d{2}$') {
      $errors += "$tag malformed release.publishedAt '$($p.release.publishedAt)' (expected YYYY-MM-DD)"
    }
    if ($p.release.companionCandidateVersion -and $p.release.companionCandidateVersion -notmatch '^\d+\.\d+\.\d+(-[a-zA-Z0-9._]+)?$') {
      $errors += "$tag malformed release.companionCandidateVersion '$($p.release.companionCandidateVersion)'"
    }
    if ($p.release.sourceCommit -and $p.release.sourceCommit -notmatch '^[0-9a-f]{40}$') {
      $errors += "$tag malformed release.sourceCommit '$($p.release.sourceCommit)' (expected 40 lowercase hex chars)"
    }
    if ($p.packageId -and $p.packageId -notmatch '^[a-z][a-z0-9]*(\.[a-z][a-z0-9]*)+$') {
      $errors += "$tag malformed packageId '$($p.packageId)' (expected reverse-domain id like com.example.app)"
    }

    # PUBLIC_RELEASE must have public version and at least one downloadable artifact
    if ($p.release.releaseStatus -eq 'PUBLIC_RELEASE') {
      if ([string]::IsNullOrWhiteSpace($p.release.publicVersion)) {
        $errors += "$tag releaseStatus PUBLIC_RELEASE but release.publicVersion is empty"
      }
      if (-not $p.artifacts -or $p.artifacts.Count -eq 0) {
        if ($p.state -ne 'pilot') { $errors += "$tag releaseStatus PUBLIC_RELEASE but no artifacts listed" }
      }
    }
    if ($p.release.releaseStatus -eq 'WITHDRAWN') {
      if (-not [string]::IsNullOrWhiteSpace([string]$p.release.publicVersion)) { $errors += "$tag WITHDRAWN release must not expose release.publicVersion as current" }
      if ($p.release.withdrawnVersion -notmatch '^\d+\.\d+\.\d+$') { $errors += "$tag WITHDRAWN release requires release.withdrawnVersion" }
      if (-not [string]::IsNullOrWhiteSpace([string]$p.downloadUrl)) { $errors += "$tag WITHDRAWN release must not expose downloadUrl" }
      if (-not $p.presentation.downloadUnavailable) { $errors += "$tag WITHDRAWN release requires presentation.downloadUnavailable" }
      foreach ($a in @($p.artifacts)) {
        if ($a.downloadUrl -or $a.sha256Url) { $errors += "$tag WITHDRAWN release artifact URLs must be cleared; retain historical checksum and filename only" }
      }
    }

    # Candidate must not silently replace public version
    if ($p.release.candidateVersion -and $p.release.publicVersion -and $p.release.candidateVersion -eq $p.release.publicVersion) {
      $errors += "$tag candidateVersion equals publicVersion ($($p.release.publicVersion)); must not silently replace public version"
    }
  }

  # Legacy display-node digest. This field is rendered on product pages via
  # {{product.sha256}} and is the hashBlock fallback, so it is canonical rendered
  # truth and obeys the same representation rule as artifact digests.
  if ($p.sha256) {
    if ($p.sha256 -notmatch '^[0-9a-fA-F]{64}$') {
      $errors += "$tag sha256 must be exactly 64 hex chars: '$($p.sha256)'"
    } elseif ($p.sha256 -cnotmatch '^[0-9a-f]{64}$') {
      $errors += "$tag sha256 must be lowercase hex (canonical representation): '$($p.sha256)'"
    }
  }

  # Artifact invariants
  if ($p.artifacts) {
    $aIndex = 0
    foreach ($a in $p.artifacts) {
      $aTag = "$tag artifact[$aIndex]"
      if ($a.sha256) {
        # Lowercase is the canonical representation. Hex is case-insensitive as a
        # value, so uppercase would still be the same digest — but it defeats
        # string comparison against sha256sum/Get-FileHash output and against the
        # JSON registry, so it is rejected rather than silently accepted.
        if ($a.sha256 -notmatch '^[0-9a-fA-F]{64}$') {
          $errors += "$aTag sha256 must be exactly 64 hex chars: '$($a.sha256)'"
        } elseif ($a.sha256 -cnotmatch '^[0-9a-f]{64}$') {
          $errors += "$aTag sha256 must be lowercase hex (canonical representation): '$($a.sha256)'"
        }
      }
      if ($a.downloadUrl) {
        if ($a.downloadUrl -match '^(file|localhost|127\.0\.0\.1|10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)') {
          $errors += "$aTag downloadUrl is not a public first-party URL: $($a.downloadUrl)"
        }
      }
      if ($a.signingStatus -and -not ($allowedSigningStatuses -contains $a.signingStatus)) {
        $errors += "$aTag unknown signingStatus '$($a.signingStatus)'"
      }
      $aIndex++
    }
  }

  # Version-literal drift: artifact filenames and URLs embed the version as a
  # literal (…/v1.1.0/Reality-Gate-1.1.0-….zip), independently of
  # release.publicVersion. Without this check, bumping publicVersion while leaving
  # the artifact URLs on the previous build would render a new version number next
  # to a download link and checksum for the old one, and nothing would fail.
  if ($p.artifacts) {
    $declaredVersions = @(
      $p.release.publicVersion, $p.release.candidateVersion,
      $p.release.companionPublicVersion, $p.release.withdrawnVersion,
      $p.companionVersion, $p.currentLocalVersion, $p.version
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    # A pre-release candidateVersion like "0.2.3-rc1" also declares its base
    # semver "0.2.3", which appears in artifact filenames and URLs.
    $baseSemvers = @($declaredVersions | ForEach-Object {
      if ($_ -match '^(\d+\.\d+\.\d+)-') { $Matches[1] }
    }) | Where-Object { $_ }
    $declaredVersions = @($declaredVersions + $baseSemvers) | Select-Object -Unique
    # Versions a PUBLIC_RELEASE artifact is allowed to advertise: only versions of
    # PUBLIC channels. The shared projection sets release.publicVersion from the
    # primary platform's PUBLIC channel and release.companionPublicVersion from
    # the other platform's PUBLIC channel. companionVersion and currentLocalVersion
    # are presentation lanes (releasePresentation.companionDisplayTrack and
    # localVersionLane) that may name a BUILT or CANDIDATE build, so they count as
    # declared above but are never admitted here. A candidate-only or built-only
    # version must never appear on something the public can download.
    $publicVersions = @($p.release.publicVersion, $p.release.companionPublicVersion) |
      Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    $aIndex = 0
    foreach ($a in $p.artifacts) {
      $aTag = "$tag artifact[$aIndex]"
      $blob = "$($a.filename) $($a.downloadUrl) $($a.sha256Url)"
      $embedded = @([regex]::Matches($blob, '(?<![\d.])(\d+\.\d+\.\d+)(?![\d.])') |
                    ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
      foreach ($v in $embedded) {
        if ($declaredVersions -notcontains $v) {
          $errors += "$aTag embeds version $v which $($p.id) does not declare (declared: $($declaredVersions -join ', '))"
        }
      }
      if ($a.downloadUrl -and $p.release -and $p.release.releaseStatus -eq 'PUBLIC_RELEASE' -and $embedded.Count -gt 0) {
        $nonPublic = @($embedded | Where-Object { $publicVersions -notcontains $_ })
        if ($nonPublic.Count -gt 0) {
          $errors += "$aTag is publicly downloadable under PUBLIC_RELEASE but advertises non-public version(s) $($nonPublic -join ', ') (public: $($publicVersions -join ', '))"
        }
      }
      $aIndex++
    }
  }

  # Verification invariants
  if ($p.verification) {
    if (-not ($allowedVerificationStatuses -contains $p.verification.status)) {
      $errors += "$tag unknown verification.status '$($p.verification.status)'"
    }
    if ($p.verification.verifiedAt -and $p.verification.verifiedAt -notmatch '^\d{4}-\d{2}-\d{2}$') {
      $errors += "$tag malformed verification.verifiedAt '$($p.verification.verifiedAt)'"
    }
    if ($p.verification.verificationType) {
      foreach ($vt in $p.verification.verificationType) {
        if (-not ($allowedVerificationTypes -contains $vt)) {
          $errors += "$tag unknown verificationType '$vt'"
        }
      }
    }
    if ($p.verification.status -eq 'VERIFIED' -and -not $p.verification.verifiedAt) {
      $errors += "$tag verification.status VERIFIED but verifiedAt missing"
    }
  }

  # Privacy / leak checks on canonical and legacy fields
  $leakTargets = @($p.downloadUrl, $p.sha256Url, $p.releaseNote, $p.build)
  if ($p.artifacts) { foreach ($a in $p.artifacts) { $leakTargets += @($a.downloadUrl, $a.sha256Url, $a.filename) } }
  if ($p.evidence) { foreach ($e in $p.evidence) { $leakTargets += $e.url } }
  foreach ($lt in $leakTargets) {
    if ($lt -and ($lt -match 'C:\\Users\\' -or $lt -match '\\\\[^\\]+\\' -or $lt -match 'bearer\s+' -or $lt -match 'token=|api[_-]?key' -or $lt -match '^file://' -or $lt -match '^http://localhost' -or $lt -match '127\.0\.0\.1' -or $lt -match '\.r2\.dev')) {
      # r2.dev is allowed only if explicitly documented as a staging/diagnostic path; canonical public metadata should prefer downloads.theprooffoundry.com
      if ($lt -match '\.r2\.dev') {
        $errors += "$tag canonical public URL still uses raw .r2.dev provider: $lt"
      } elseif ($lt -match 'C:\\Users\\|\\\\[^\\]+\\|bearer\s+|token=|api[_-]?key|^file://|^http://localhost|127\.0\.0\.1') {
        $errors += "$tag potential private path/secret in public data: $lt"
      }
    }
  }

  # CTA must not promise a download when no artifact exists
  if ($p.cta -like 'Download*' -and [string]::IsNullOrWhiteSpace($p.downloadUrl)) {
    $errors += "$tag cta says Download but downloadUrl is empty"
  }

  # A download label must name the version of the artifact it downloads. For a
  # release candidate, that is the candidate version rather than the last public
  # release shown in the state line.
  $canonicalDownloadVersion = if ($p.release -and $p.release.releaseStatus -eq 'RELEASE_CANDIDATE' -and $p.release.candidateVersion) {
    $p.release.candidateVersion
  } elseif ($p.release -and $p.release.publicVersion) {
    $p.release.publicVersion
  } else {
    $p.version
  }
  if ($p.downloadLabel -like 'Download*' -and -not [string]::IsNullOrWhiteSpace($canonicalDownloadVersion)) {
    if ($p.downloadLabel -notlike "*$canonicalDownloadVersion*") {
      $errors += "$tag downloadLabel '$($p.downloadLabel)' omits canonical download version $canonicalDownloadVersion"
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($p.downloadLabel) -and [string]::IsNullOrWhiteSpace($p.downloadUrl)) {
    $errors += "$tag downloadLabel set but downloadUrl is empty"
  }
}

# Visitor-facing presentation guards. The availability taxonomy must label every
# derived availability, and every visible product must land in exactly one
# homepage group. Without this a new release state could silently drop a product
# off the homepage, show it twice, or blank its badge — and still report success.
# Availability is derived inline here (the shared helpers are defined later in
# the file) and must stay in sync with VisitorAvailability(): a product is
# AVAILABLE when a public release exists, regardless of its newest build lane.
$visibleProducts = @($manifest.products | Where-Object { $_.visible })
foreach ($p in $visibleProducts) {
  $rs = if ($p.release -and $p.release.releaseStatus) { $p.release.releaseStatus } else { '' }
  if ([string]::IsNullOrWhiteSpace($rs)) {
    $errors += "[$($p.id)] visible product has no release.releaseStatus, so no card state layer can be derived"
    continue
  }
  $pubVersion = if ($p.release -and $p.release.publicVersion) { "$($p.release.publicVersion)" } else { '' }
  $avail = if ($p.release.releaseStatus -eq 'WITHDRAWN') { 'WITHDRAWN' } elseif (-not [string]::IsNullOrWhiteSpace($pubVersion)) { 'AVAILABLE' } else { 'NO_PUBLIC_RELEASE' }
  if (-not $manifest.availabilityTaxonomy -or -not $manifest.availabilityTaxonomy.labels.$avail) {
    $errors += "[$($p.id)] derived availability '$avail' has no availabilityTaxonomy label; the card badge would render blank"
  }
  $matchingGroups = @($manifest.productGroups | Where-Object { $_.availability -contains $avail })
  if ($matchingGroups.Count -eq 0) {
    $errors += "[$($p.id)] availability '$avail' matches no productGroups entry; the product would vanish from the homepage"
  } elseif ($matchingGroups.Count -gt 1) {
    $errors += "[$($p.id)] availability '$avail' matches $($matchingGroups.Count) productGroups ($($matchingGroups.id -join ', ')); it would be listed more than once"
  }

  # A card CTA that names a version must name a version the manifest actually
  # authorizes for this product — never an invented or stale number.
  $ctaText = if ($p.presentation -and $p.presentation.cardCta) { $p.presentation.cardCta } else { '' }
  if ($ctaText -match 'v(\d[\w.\-]*)') {
    $ctaVersion = $Matches[1]
    $authorized = @()
    if ($p.release -and $p.release.publicVersion)   { $authorized += $p.release.publicVersion }
    if ($p.release -and $p.release.candidateVersion) { $authorized += $p.release.candidateVersion }
    if ($authorized -notcontains $ctaVersion) {
      $errors += "[$($p.id)] cardCta names version v$ctaVersion but the manifest authorizes only: $($authorized -join ', ')"
    }
  }

  # The card CTA deep-links into a section of the product page. A missing anchor
  # would land the visitor at the top of the page with no explanation, so the
  # target section must actually exist in that product's template.
  $anchor = if (-not [string]::IsNullOrWhiteSpace($p.downloadUrl)) { 'download' } else { 'release-status' }
  $tplPath = Join-Path $root ("$($p.id).html")
  if (Test-Path $tplPath) {
    $tplBody = [System.IO.File]::ReadAllText($tplPath)
    if ($tplBody -notmatch ('id\s*=\s*"' + [regex]::Escape($anchor) + '"')) {
      $errors += "[$($p.id)] card CTA targets #$anchor but $($p.id).html has no element with id=`"$anchor`""
    }
  }
}
if (-not $manifest.trustStrip -or @($manifest.trustStrip).Count -eq 0) {
  $errors += "[trustStrip] missing or empty; the homepage trust strip would render as an empty row"
} else {
  $tsIndex = 0
  foreach ($ts in @($manifest.trustStrip)) {
    if ([string]::IsNullOrWhiteSpace($ts.label)) { $errors += "[trustStrip[$tsIndex]] missing label" }
    if ([string]::IsNullOrWhiteSpace($ts.note))  { $errors += "[trustStrip[$tsIndex]] missing note" }
    $tsIndex++
  }
}

# Site verification receipt must exist and be self-consistent. The receipt is
# linked from /proof/ as public evidence, so a missing file would publish a dead
# evidence link — and the file it points at must be present in a fresh checkout,
# not merely on the machine that happens to have built the site.
if ($manifest.siteVerification) {
  $sv = $manifest.siteVerification
  if ([string]::IsNullOrWhiteSpace($sv.receiptPath)) {
    $errors += "[siteVerification] receiptPath is empty"
  } else {
    if ($sv.receiptPath -notlike '/*') {
      $errors += "[siteVerification] receiptPath must be a site-absolute path: $($sv.receiptPath)"
    }
    $receiptRel  = $sv.receiptPath.TrimStart('/')
    $receiptFile = Join-Path $root ($receiptRel -replace '/', [IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path $receiptFile)) {
      $errors += "[siteVerification] receiptPath does not exist in the repository: $($sv.receiptPath)"
    } else {
      # Existing on the machine that happens to be building is not sufficient.
      # /proof/ links this file as public evidence, so it must survive a fresh
      # clone; only git can answer that. Repo location is discovered, never
      # hardcoded, so this works in any checkout or CI workspace.
      $gitCmd = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
      if (-not $gitCmd) {
        $errors += "[siteVerification] cannot prove receipt '$($sv.receiptPath)' is tracked: git executable not found on PATH. Public evidence must be provably committed, so this is treated as a failure rather than assumed valid."
      } else {
        $null = & $gitCmd.Source -C $root rev-parse --is-inside-work-tree 2>$null
        if ($LASTEXITCODE -ne 0) {
          $errors += "[siteVerification] cannot prove receipt '$($sv.receiptPath)' is tracked: '$root' is not inside a git work tree. Public evidence must be provably committed, so this is treated as a failure rather than assumed valid."
        } else {
          $null = & $gitCmd.Source -C $root ls-files --error-unmatch -- $receiptRel 2>$null
          if ($LASTEXITCODE -ne 0) {
            $errors += "[siteVerification] receipt '$($sv.receiptPath)' exists locally but is NOT tracked by git; a fresh clone would publish a dead evidence link. Fix with: git add $receiptRel"
          }
        }
      }
    }
  }
  if ([string]::IsNullOrWhiteSpace($sv.receiptDate)) {
    $errors += "[siteVerification] receiptDate is empty"
  } elseif ($sv.receiptDate -notmatch '^\d{4}-\d{2}-\d{2}$') {
    $errors += "[siteVerification] malformed receiptDate '$($sv.receiptDate)' (expected YYYY-MM-DD)"
  } elseif ($sv.receiptPath -and $sv.receiptPath -notlike "*$($sv.receiptDate)*") {
    $errors += "[siteVerification] receiptDate $($sv.receiptDate) does not match receiptPath $($sv.receiptPath)"
  }
}

# Live templates must not carry canonical artifact digests as literals. A digest
# duplicated into HTML is a second source of truth: bumping the manifest would
# leave the page advertising the previous build's checksum, and nothing would
# fail. Only literals that *equal a canonical digest* are rejected — an
# illustrative hash in a documentation code sample is not canonical truth and is
# therefore untouched by this rule, with no filename or hash exemption list to
# maintain.
$canonicalDigests = @{}
foreach ($p in $manifest.products) {
  if ($p.sha256) { $canonicalDigests[$p.sha256.ToLowerInvariant()] = "$($p.id) display node" }
  if ($p.artifacts) {
    $ai = 0
    foreach ($a in @($p.artifacts)) {
      if ($a.sha256) {
        $label = "$($p.id) artifact[$ai]"
        if ($a.filename) { $label += " ($($a.filename))" }
        $canonicalDigests[$a.sha256.ToLowerInvariant()] = $label
        # Record the token that should be used instead.
        $canonicalDigests["token:$($a.sha256.ToLowerInvariant())"] = "{{product.artifacts.$ai.sha256}}"
      }
      $ai++
    }
  }
}
# H13: templates now live as root *.html plus products/<id>/content.html slots.
$templateFiles = @(Get-ChildItem -Path $root -Filter '*.html' -File | ForEach-Object { @{ File = $_; Label = $_.Name } })
$templateFiles += @(Get-ChildItem -Path $script:productsDir -Filter 'content.html' -Recurse -File | ForEach-Object { @{ File = $_; Label = "products/$($_.Directory.Name)/content.html" } })
foreach ($tpl in $templateFiles) {
  $tplText = [System.IO.File]::ReadAllText($tpl.File.FullName)
  foreach ($m in [regex]::Matches($tplText, '(?<![0-9a-fA-F])[0-9a-fA-F]{64}(?![0-9a-fA-F])')) {
    $key = $m.Value.ToLowerInvariant()
    if ($canonicalDigests.ContainsKey($key)) {
      $useToken = if ($canonicalDigests.ContainsKey("token:$key")) { $canonicalDigests["token:$key"] } else { '{{product.artifactSha256}}' }
      $errors += "[template] $($tpl.Label) hardcodes the canonical SHA-256 of $($canonicalDigests[$key]); replace the literal with $useToken so the digest cannot drift from the manifest"
    }
  }
}

# Canonical literal guard (H10): URLs, artifact filenames and receipt ids that are
# manifest-owned must not be retyped in templates — a stale copy is exactly the
# failure mode H10 exists to prevent. Report the token that should be used.
$canonicalLiterals = @{}
foreach ($p in $manifest.products) {
  $litTag = "$($p.id)"
  if ($p.downloadUrl) { $canonicalLiterals[$p.downloadUrl] = "$litTag product downloadUrl" }
  if ($p.sha256Url)   { $canonicalLiterals[$p.sha256Url]   = "$litTag product sha256Url" }
  if ($p.verification -and $p.verification.receiptId) { $canonicalLiterals[$p.verification.receiptId] = "$litTag verification.receiptId" }
  if ($p.release -and $p.release.sourceCommit) { $canonicalLiterals[$p.release.sourceCommit] = "$litTag release.sourceCommit" }
  if ($p.packageId) { $canonicalLiterals[$p.packageId] = "$litTag packageId" }
  $ai = 0
  foreach ($a in @($p.artifacts)) {
    if ($a.filename)    { $canonicalLiterals[$a.filename]    = "$litTag artifact[$ai] filename" }
    if ($a.downloadUrl) { $canonicalLiterals[$a.downloadUrl] = "$litTag artifact[$ai] downloadUrl" }
    if ($a.sha256Url)   { $canonicalLiterals[$a.sha256Url]   = "$litTag artifact[$ai] sha256Url" }
    $ai++
  }
  $pi = 0
  foreach ($u in @($p.proofLinks)) { if ($u) { $canonicalLiterals[$u] = "$litTag proofLinks[$pi]" }; $pi++ }
  if ($p.evidence -is [array]) { $ei = 0; foreach ($e in $p.evidence) { if ($e.url) { $canonicalLiterals[$e.url] = "$litTag evidence[$ei].url" }; $ei++ } }
}
foreach ($tpl in $templateFiles) {
  $tplText = [System.IO.File]::ReadAllText($tpl.File.FullName)
  foreach ($lit in $canonicalLiterals.Keys) {
    if ($tplText.Contains($lit)) {
      $errors += "[template] $($tpl.Label) hardcodes canonical literal '$lit' ($($canonicalLiterals[$lit])); render it through the matching product token instead so it cannot drift from the manifest"
    }
  }
}

foreach ($k in $requiredStateWords) {
  if (-not $manifest.labels -or -not $manifest.labels.PSObject.Properties[$k] -or [string]::IsNullOrWhiteSpace([string]$manifest.labels.$k)) { $errors += "[labels] site-manifest.json labels.$k is required (derived-state wording)" }
}
foreach ($c in @($evidenceClassStates.Keys)) {
  if (-not $manifest.labels -or -not $manifest.labels.evidenceNotes -or [string]::IsNullOrWhiteSpace([string]$manifest.labels.evidenceNotes.$c)) { $errors += "[labels] site-manifest.json labels.evidenceNotes.$c is required" }
}
# A-13: website-authored dated notes beside custody-pinned limits
# (site-manifest.json limitNotes). A note is presentation only: it never edits
# the limit, and it must still annotate the limit it was written for. If an
# upstream re-vendor rewords or reorders that limit, the anchor stops matching
# and the build fails until the note is reviewed.
if ($null -ne $manifest.PSObject.Properties['limitNotes']) {
  $lnSeen = @{}
  $lnPos = 0
  foreach ($lnEntry in @($manifest.limitNotes)) {
    $lnTag = "[limitNotes[$lnPos]]"
    $lnIdx = $lnEntry.limitIndex
    $lnProduct = @($manifest.products | Where-Object { [string]$_.id -ceq [string]$lnEntry.productId }) | Select-Object -First 1
    if (-not $lnProduct) {
      $errors += "$lnTag unknown productId '$($lnEntry.productId)'"
    } elseif (($lnIdx -isnot [int] -and $lnIdx -isnot [long]) -or $lnIdx -lt 0 -or $lnIdx -ge @($lnProduct.limits).Count) {
      $errors += "$lnTag limitIndex '$lnIdx' is not a limit of $($lnEntry.productId)"
    } elseif ([string]::IsNullOrWhiteSpace([string]$lnEntry.anchor) -or -not ([string]@($lnProduct.limits)[$lnIdx]).Contains([string]$lnEntry.anchor)) {
      $errors += "$lnTag anchor '$($lnEntry.anchor)' is not in $($lnEntry.productId) limit $lnIdx; review the note against the current custody limit"
    }
    if ([string]$lnEntry.asOf -notmatch '^\d{4}-\d{2}-\d{2}$') { $errors += "$lnTag malformed asOf '$($lnEntry.asOf)' (expected YYYY-MM-DD)" }
    if ([string]::IsNullOrWhiteSpace([string]$lnEntry.note)) { $errors += "$lnTag note is empty" }
    $lnKey = "$($lnEntry.productId)#$lnIdx"
    if ($lnSeen.ContainsKey($lnKey)) { $errors += "$lnTag duplicates the note for $lnKey" } else { $lnSeen[$lnKey] = $true }
    $lnPos++
  }
}

if ($errors.Count -gt 0) {
  Write-Host "==> MANIFEST VALIDATION FAILED" -ForegroundColor Red
  $errors | ForEach-Object { Write-Host "   - $_" -ForegroundColor Red }
  exit 1
}
Write-Host "==> Manifest validated: $($manifest.products.Count) products, $($errors.Count) errors" -ForegroundColor Green

if ($ValidateOnly) { exit 0 }

# ─────────────────────────────────────────────────────────────────────────────
# Helpers
# ─────────────────────────────────────────────────────────────────────────────
function Read-File($path) { return [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) }

function VersionLabel($p) {
  if ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN') { return '' }
  # Prefer canonical release.publicVersion, then legacy publicVersion, then version.
  $v = if ($p.release -and $p.release.publicVersion) { $p.release.publicVersion }
       elseif (-not [string]::IsNullOrWhiteSpace($p.publicVersion)) { $p.publicVersion }
       elseif (-not [string]::IsNullOrWhiteSpace($p.version))      { $p.version }
       else { return '' }
  return "v$v"
}

function CandidateVersionLabel($p) {
  if ($p.release -and $p.release.candidateVersion) { return "v$($p.release.candidateVersion)" }
  if (-not [string]::IsNullOrWhiteSpace($p.currentLocalVersion)) { return "v$($p.currentLocalVersion)" }
  return ''
}

function CurrentVersionLabel($p) {
  if ([string]::IsNullOrWhiteSpace($p.currentLocalVersion)) { return '' }
  return "Local v$($p.currentLocalVersion)"
}

function CompanionLabel($p) {
  if ([string]::IsNullOrWhiteSpace($p.companionVersion)) { return '' }
  return "Companion v$($p.companionVersion)"
}

function CompanionPublicVersionLabel($p) {
  if ($p.release -and $p.release.companionPublicVersion) { return "v$($p.release.companionPublicVersion)" }
  return ''
}

function PlatformLabel($p) {
  # Prefer the platforms array; fall back to the legacy string field.
  if ($p.platforms -is [array] -and $p.platforms.Count -gt 0) {
    return ($p.platforms -join ' + ')
  }
  if (-not [string]::IsNullOrWhiteSpace($p.platform)) {
    return $p.platform
  }
  return ''
}

function TestStatusLabel($p) {
  # testStatus is the canonical field; fall back to testCount for backward compat.
  if (-not [string]::IsNullOrWhiteSpace($p.testStatus)) { return $p.testStatus }
  if (-not [string]::IsNullOrWhiteSpace($p.testCount))  { return $p.testCount }
  return ''
}

function MetaLine($p) {
  $parts = @()
  $vl = VersionLabel $p
  if ($vl) { $parts += $vl }
  $pl = PlatformLabel $p
  if ($pl) { $parts += $pl }
  $dot = [char]0x00B7
  return ($parts -join " $dot ")
}

function StatusLine($p) {
  $parts = @()
  $status = if ($p.productStatus -and $manifest.statusTaxonomy.$($p.productStatus)) {
    $manifest.statusTaxonomy.$($p.productStatus)
  } else {
    StateLabel $p.state
  }
  if ($status) { $parts += $status }

  $public = VersionLabel $p
  $candidate = CandidateVersionLabel $p
  if (-not $public -and $candidate -and $p.release -and $p.release.releaseStatus -eq 'UNRELEASED') {
    $parts += "no public release"
    $parts += "engine $candidate"
  } elseif ($public -and $candidate -and $public -ne $candidate) {
    $parts += "public $public"
    if ($p.release -and $p.release.releaseStatus -eq 'PUBLIC_RELEASE') {
      $parts += "next $candidate"
    } else {
      $parts += "candidate $candidate"
    }
  } elseif ($public) {
    $parts += $public
  } elseif ($candidate) {
    $parts += $candidate
  }

  $platform = PlatformLabel $p
  if ($platform) { $parts += $platform }
  $dot = [char]0x00B7
  return ($parts -join " $dot ")
}

# Attribute-safe escaping (& < > " ') — also correct for text nodes: entities
# decode to the literal characters in every HTML context.
function Html-Attr($s) { return ($s -replace '&','&amp;' -replace '<','&lt;' -replace '>','&gt;' -replace '"','&quot;' -replace "'",'&#39;') }

# An optional lossless delivery derivative never replaces the module's original
# media identity. The PNG img remains the format fallback and link/alt source.
function Build-PreviewWebpSource([string]$media) {
  if ($media -cnotmatch '^/assets/[A-Za-z0-9_./-]+\.png$' -or $media -match '/\.{1,2}(?:/|$)') { return '' }
  $webp = [IO.Path]::ChangeExtension($media, '.webp')
  $file = Join-Path $root $webp.TrimStart('/')
  if (-not [IO.File]::Exists($file)) { return '' }
  return '<source type="image/webp" srcset="' + (Html-Attr $webp) + '"/>'
}

# Public-state URL policy: the only URL shapes allowed to cross into public
# surfaces are site-relative paths and https:// absolute URLs on public hosts.
# Everything else (javascript:, data:, file:, vbscript:, about:, blob:,
# filesystem:, loopback/RFC1918 hosts) is rejected as invalid public state
# BEFORE it can reach an href/src, truth JSON, or metadata surface.
function Test-PublicUrlSafe($url, $what) {
  if ([string]::IsNullOrWhiteSpace($url)) { return }
  if ($url -match '^/') { return }
  if ($url -match '^https://') {
    $h = ([uri]$url).Host
    if ($h -match '^(localhost|127\.|0\.0\.0\.0|\[?::1\]?$|10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|f[cd][0-9a-f]{0,2}:|fe[89ab][0-9a-f]{0,2}:|::ffff:|0:0:0:0:0:ffff:)' -or $h -match '^(::1|0:0:0:0:0:0:0:1)$') {
      throw "$what`: unsafe host in public URL state: $url"
    }
    return
  }
  throw "$what`: unsafe scheme in public URL state: $url"
}

# Applies the URL policy to every URL-bearing field of adapter-produced
# product state — the boundary is the adapter output, so any future
# non-manifest source is held to the same contract.
function Assert-PublicStateUrls($products) {
  foreach ($p in @($products)) {
    $tag = "product '$($p.id)'"
    foreach ($u in @($p.downloadUrl, $p.sha256Url)) { Test-PublicUrlSafe $u $tag }
    foreach ($a in @($p.artifacts)) { if ($a) { foreach ($u in @($a.url, $a.downloadUrl, $a.sha256Url)) { Test-PublicUrlSafe $u "$tag artifact" } } }
    foreach ($e in @($p.evidence)) { if ($e) { Test-PublicUrlSafe $e.url "$tag evidence" } }
    foreach ($l in @($p.proofLinks)) { Test-PublicUrlSafe $l "$tag proofLinks" }
    if ($p.verification) { Test-PublicUrlSafe $p.verification.receiptUrl "$tag verification" }
    if ($p.presentation) { Test-PublicUrlSafe $p.presentation.cardImage "$tag cardImage" }
  }
}

# ── Visitor-facing presentation ──────────────────────────────────────────────
# Two distinct concepts live here and must never be conflated:
#
#   Availability — does a public release of the PRODUCT exist? Derived from
#   release.publicVersion, not from the newest build lane. Lights Out v11.1.3
#   is the current public release; a later candidate, if present, must not
#   replace or obscure that released version.
#
#   Development lane — what releaseStatus says the newest build is doing. That
#   is engineering truth and stays on the card as a second state layer, not as
#   a mutually exclusive homepage bucket.

function VisitorAvailability($p) {
  if ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN') { return 'WITHDRAWN' }
  $pub = if ($p.release) { $p.release.publicVersion } else { $null }
  if (-not [string]::IsNullOrWhiteSpace("$pub")) { return 'AVAILABLE' }
  return 'NO_PUBLIC_RELEASE'
}

function VisitorAvailabilityLabel($p) {
  $a = VisitorAvailability $p
  if ($manifest.availabilityTaxonomy -and $manifest.availabilityTaxonomy.labels.$a) { return $manifest.availabilityTaxonomy.labels.$a }
  return $a
}

function VisitorAvailabilitySlug($p) {
  $label = VisitorAvailabilityLabel $p
  return ($label.ToLowerInvariant() -replace '[^a-z0-9]+','-').Trim('-')
}

function ProductGroupId($p) {
  $a = VisitorAvailability $p
  foreach ($g in @($manifest.productGroups)) {
    if ($g.availability -contains $a) { return $g.id }
  }
  return ''
}

# Cards lead with the public version. Candidate state is a separate detail.
# Distribution observations never change canonical release classifications.
function CardVersionLabel($p) {
  if ($p.id -eq 'lights-out') { return "$(VersionLabel $p) (Windows)" }
  return (VersionLabel $p)
}

# The card's second state layer: what the newest build lane is doing, stated
# without erasing the public release named above it. The separator is spelled as
# a char literal, not a raw middle dot: this script must survive being read as
# Windows-1252 by Windows PowerShell 5.1, and a literal UTF-8 dot in source
# would otherwise emit mojibake into the page.
function CardDetailLine($p) {
  $rs   = if ($p.release -and $p.release.releaseStatus) { $p.release.releaseStatus } else { '' }
  $pub  = if ($p.release -and $p.release.publicVersion) { "v$($p.release.publicVersion)" } else { '' }
  $cand = if ($p.release -and $p.release.candidateVersion) { "v$($p.release.candidateVersion)" } else { '' }
  $dot  = [char]0x00B7

  switch ($rs) {
    'WITHDRAWN' {
      $version = if ($p.release.withdrawnVersion) { "v$($p.release.withdrawnVersion)" } else { 'The former release' }
      return "$version withdrawn $dot no current public download"
    }
    'RELEASE_CANDIDATE' {
      if ($pub) {
        if ($p.presentation.downloadUnavailable) { return "Candidate $cand $dot downloads currently unavailable" }
        return "Candidate $cand available $dot public release remains $pub"
      }
      if ($cand) { return "Release candidate $cand" }
      return ''
    }
    'HOLD' {
      if ($p.id -eq 'lights-out' -and $p.release.companionPublicVersion) {
        return "Android companion public v$($p.release.companionPublicVersion) $dot Windows and Android $cand candidates on hold $dot public downloads currently unavailable"
      }
      if ($cand) { return "Candidate $cand on hold $dot public download currently unavailable" }
      return ''
    }
    'ACTIVE_PROOF' {
      if ($cand) { return "$cand candidate in proof" }
      return ''
    }
    'PUBLIC_RELEASE' {
      if ($cand -and (!$pub -or "v$cand" -ne $pub)) { if (-not [string]::IsNullOrWhiteSpace([string]$p.candidateStatus)) { return [string]$p.candidateStatus }; return "Next build $cand in progress" }
      return ''
    }
    'FROZEN' {
      if ($cand -and (!$pub -or "v$cand" -ne $pub)) { if (-not [string]::IsNullOrWhiteSpace([string]$p.candidateStatus)) { return [string]$p.candidateStatus }; return "Next build $cand in progress" }
      return ''
    }
    'UNRELEASED' {
      if ($cand) { return "Engine $cand $dot not yet packaged under this name" }
      return 'No public release yet'
    }
    default { return '' }
  }
}

function CardCtaHref($p) {
  $anchor = if (-not [string]::IsNullOrWhiteSpace($p.downloadUrl)) { 'download' } else { 'release-status' }
  return "$($p.route)#$anchor"
}

# The card's secondary action points into the receipts page rather than a
# per-product proof section, because the receipt anchor is generated for every
# visible product by Build-ReceiptCards and therefore cannot dead-end. Product
# pages use different local section names for their proof content.
function CardProofHref($p) {
  return "$($manifest.proofRegistryPath -replace 'index\.json$','')#receipt-$($p.id)"
}

function IsExternalUrl($url) {
  return $url -like 'http://*' -or $url -like 'https://*'
}

# ISO date (YYYY-MM-DD) to the site's long display form ("17 September 2026").
function IsoDateLabel([string]$iso) {
  if ([string]::IsNullOrWhiteSpace($iso)) { return '' }
  return [datetime]::ParseExact($iso, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture).ToString('d MMMM yyyy', [Globalization.CultureInfo]::InvariantCulture)
}
function IsFileDownload($url) {
  return $url -like '*.zip' -or $url -like '*.exe' -or $url -like '*.apk'
}

# Recorded artifacts this site does not offer: presentation names them by 0-based
# artifacts[] index (presentation.unofferedArtifacts), never by filename or URL.
# Lenient here (indexes outside the list are ignored); Build-ProofRegistry fails
# the build on an index the record does not list, after every page has rendered.
# Callers wrap the result in @().
function Get-UnofferedArtifactIndexes($p) {
  if (-not $p -or -not $p.presentation -or -not $p.presentation.PSObject.Properties['unofferedArtifacts']) { return @() }
  $recorded = @($p.artifacts).Count
  return @(@($p.presentation.unofferedArtifacts) | Where-Object { ($_ -is [int] -or $_ -is [long]) -and [long]$_ -ge 0 -and [long]$_ -lt $recorded } | ForEach-Object { [int]$_ } | Sort-Object -Unique)
}

# A record can name a public companion version without publishing a companion
# file. Compact surfaces call the companion offered only when this site offers
# an artifact for a platform other than the first (primary) artifact's.
function Test-CompanionDownloadOffered($p) {
  $arts = @($p.artifacts)
  $withheld = @(Get-UnofferedArtifactIndexes $p)
  for ($i = 1; $i -lt $arts.Count; $i++) {
    if ($arts[$i].downloadUrl -and $withheld -notcontains $i -and [string]$arts[$i].platform -ne [string]$arts[0].platform) { return $true }
  }
  return $false
}

# Resolve computed blocks for a product from canonical data (release/artifacts/verification)
function ProductTokens($p) {
  $tokens = @{}
  $tokens['id']                  = $p.id
  $tokens['name']                = $p.name
  $tokens['displayName']         = $p.displayName
  # Homepage-facing short label (H2 naming consistency); canonical name stays authoritative elsewhere.
  $tokens['homeName']            = if ($p.homeName) { $p.homeName } else { $p.name }
  $tokens['route']               = $p.route
  $tokens['state']               = $p.state
  $tokens['statusLabel']         = StateLabel $p.state
  $tokens['productStatus']       = if ($p.productStatus) { $p.productStatus } else { '' }
  $tokens['productStatusLabel']  = if ($p.productStatus -and $manifest.statusTaxonomy.$($p.productStatus)) { $manifest.statusTaxonomy.$($p.productStatus) } else { $tokens['statusLabel'] }
  $tokens['availabilityStatement'] = if ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN') { "The former v$(Html-Attr $p.release.withdrawnVersion) release is withdrawn and no public download is available." } elseif ($p.release -and $p.release.publicVersion) { "The public v$(Html-Attr $p.release.publicVersion) release is available." } else { 'No current public release is available.' }
  $tokens['versionLabel']        = VersionLabel $p
  $tokens['withdrawnVersionLabel'] = if ($p.release -and $p.release.withdrawnVersion) { "v$($p.release.withdrawnVersion)" } else { '' }
  $tokens['withdrawalNotice']    = if ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN') { "<p class=`"availability-notice`"><strong>Withdrawn:</strong> v$(Html-Attr $p.release.withdrawnVersion) is not available for download. $(Html-Attr $p.presentation.downloadNotice)</p>" } else { '' }
  $tokens['candidateVersionLabel'] = CandidateVersionLabel $p
  $tokens['candidateStatus']     = if (-not [string]::IsNullOrWhiteSpace([string]$p.candidateStatus)) { [string]$p.candidateStatus } else { '' }
  $tokens['currentVersionLabel'] = CurrentVersionLabel $p
  $tokens['companionLabel']      = CompanionLabel $p
  $tokens['companionPublicVersionLabel'] = CompanionPublicVersionLabel $p
  # H10 public-truth tokens — narrow fields and derivations for current-state facts.
  $tokens['companionVersion']    = if ($p.companionVersion) { $p.companionVersion } else { '' }
  $tokens['companionCandidateVersion'] = if ($p.release -and $p.release.companionCandidateVersion) { $p.release.companionCandidateVersion } else { '' }
  $tokens['companionCandidateVersionLabel'] = if ($tokens['companionCandidateVersion']) { "v$($tokens['companionCandidateVersion'])" } else { '' }
  $tokens['sourceCommit']        = if ($p.release -and $p.release.sourceCommit) { $p.release.sourceCommit } else { '' }
  $tokens['receiptId']           = if ($p.verification -and $p.verification.receiptId) { $p.verification.receiptId } else { '' }
  $tokens['packageId']           = if ($p.packageId) { $p.packageId } else { '' }
  $tokens['publishedAtLabel']    = IsoDateLabel $p.release.publishedAt
  $tokens['checkedAtLabel']      = if ($p.verification -and $p.verification.checkedAt) { IsoDateLabel $p.verification.checkedAt } else { '' }
  $tokens['version']             = $p.version
  $tokens['meta']                = MetaLine $p
  $tokens['statusLine']          = StatusLine $p
  $tokens['visitorStatusLabel']  = VisitorAvailabilityLabel $p
  $tokens['visitorStatusSlug']   = VisitorAvailabilitySlug $p
  $tokens['groupId']             = ProductGroupId $p
  $tokens['cardVersionLabel']    = CardVersionLabel $p
  $tokens['cardDetailLine']      = CardDetailLine $p
  $tokens['cardCtaHref']         = CardCtaHref $p
  $tokens['cardProofHref']       = CardProofHref $p
  $tokens['valueLine']           = if ($p.presentation -and $p.presentation.valueLine) { $p.presentation.valueLine } else { $p.cardSummary }
  $tokens['cardImage']           = if ($p.presentation) { $p.presentation.cardImage } else { '' }
  $tokens['cardImageWidth']      = if ($p.presentation) { $p.presentation.cardImageWidth } else { '' }
  $tokens['cardImageHeight']     = if ($p.presentation) { $p.presentation.cardImageHeight } else { '' }
  $tokens['cardImageAlt']        = if ($p.presentation) { $p.presentation.cardImageAlt } else { '' }
  $tokens['cardCta']             = if ($p.presentation -and $p.presentation.cardCta) { $p.presentation.cardCta } else { $p.cta }
  $tokens['platform']            = PlatformLabel $p
  $tokens['summary']             = $p.summary
  $tokens['cardSummary']         = if (-not [string]::IsNullOrWhiteSpace($p.cardSummary)) { $p.cardSummary } else { $p.summary }
  $tokens['markSvg']             = if (-not [string]::IsNullOrWhiteSpace($p.markSvg)) { $p.markSvg } else { '' }
  $tokens['cta']                 = $p.cta
  $tokens['distType']            = $p.distType
  $tokens['build']               = $p.build
  $tokens['testStatus']          = TestStatusLabel $p
  $tokens['testCount']           = $p.testCount
  $tokens['proofStatus']         = $p.proofStatus
  $tokens['lastVerified']        = if ($p.verification -and $p.verification.verifiedAt) { $p.verification.verifiedAt } else { $p.lastVerified }
  $tokens['downloadUrl']         = $p.downloadUrl
  $tokens['downloadLabel']       = $p.downloadLabel
  $tokens['sha256']              = $p.sha256
  $tokens['sha256Url']           = $p.sha256Url
  $tokens['releaseNote']         = $p.releaseNote
  # One authored presentation statement per product (Reality Gate: the dateless withdrawn story).
  $tokens['statusStatement']     = if (-not [string]::IsNullOrWhiteSpace([string]$p.statusStatement)) { [string]$p.statusStatement } else { '' }

  # Canonical release / artifact / verification derived tokens
  $pubVer = if ($p.release -and $p.release.publicVersion) { $p.release.publicVersion } else { if ($p.version) { $p.version } else { '' } }
  $canVer = if ($p.release -and $p.release.candidateVersion) { $p.release.candidateVersion } else { if ($p.currentLocalVersion) { $p.currentLocalVersion } else { '' } }
  $tokens['publicVersion']       = $pubVer
  $tokens['candidateVersion']    = $canVer
  $tokens['releaseStatus']       = if ($p.release -and $p.release.releaseStatus) { $p.release.releaseStatus } else { '' }
  $tokens['publishedAt']         = if ($p.release -and $p.release.publishedAt) { $p.release.publishedAt } else { '' }
  $tokens['verificationStatus']  = if ($p.verification -and $p.verification.status) { $p.verification.status } else { 'PENDING' }

  # Primary artifact for product-page display (first downloadable artifact, or first artifact)
  $primaryArtifact = $null
  if ($p.artifacts) {
    foreach ($a in $p.artifacts) { if (-not [string]::IsNullOrWhiteSpace($a.downloadUrl) -or $a.sha256) { $primaryArtifact = $a; break } }
  }
  $tokens['artifactFilename']    = if ($primaryArtifact) { $primaryArtifact.filename } else { '' }
  $tokens['artifactSha256']      = if ($primaryArtifact) { $primaryArtifact.sha256 } else { if ($p.sha256) { $p.sha256 } else { '' } }
  $tokens['artifactDownloadUrl'] = if ($primaryArtifact) { $primaryArtifact.downloadUrl } else { if ($p.downloadUrl) { $p.downloadUrl } else { '' } }
  $tokens['artifactSha256Url']   = if ($primaryArtifact) { $primaryArtifact.sha256Url } else { if ($p.sha256Url) { $p.sha256Url } else { '' } }
  $tokens['artifactSigningStatus'] = if ($primaryArtifact -and $primaryArtifact.signingStatus) { $primaryArtifact.signingStatus } else { 'UNSIGNED' }

  # Artifact-indexed tokens: {{product.artifacts.N.sha256}} and friends.
  # The unqualified artifact* tokens above resolve to the *primary* artifact, so a
  # page that means "the proof bundle" or "the Android companion" cannot express
  # that with them — it would silently bind the desktop build's digest instead.
  # Indexes match the manifest array positions exactly (0-based), so a template
  # reference can be checked against canonical data by eye.
  if ($p.artifacts) {
    for ($ai = 0; $ai -lt @($p.artifacts).Count; $ai++) {
      $art = @($p.artifacts)[$ai]
      $tokens["artifacts.$ai.sha256"]        = if ($art.sha256)        { $art.sha256 }        else { '' }
      $tokens["artifacts.$ai.filename"]      = if ($art.filename)      { $art.filename }      else { '' }
      $tokens["artifacts.$ai.downloadUrl"]   = if ($art.downloadUrl)   { $art.downloadUrl }   else { '' }
      $tokens["artifacts.$ai.sha256Url"]     = if ($art.sha256Url)     { $art.sha256Url }     else { '' }
      $tokens["artifacts.$ai.signingStatus"] = if ($art.signingStatus) { $art.signingStatus } else { 'UNSIGNED' }
      $tokens["artifacts.$ai.platform"]      = if ($art.platform)      { $art.platform }      else { '' }
    }
  }

  # proofLinks-indexed tokens: {{product.proofLinks.N}} → canonical release-record URL.
  if ($p.proofLinks) {
    for ($li = 0; $li -lt @($p.proofLinks).Count; $li++) {
      $tokens["proofLinks.$li"] = $p.proofLinks[$li]
    }
  }

  # tests-indexed tokens: {{product.tests.N.label}} / {{product.tests.N.result}}.
  if ($p.tests -is [array]) {
    for ($ti = 0; $ti -lt @($p.tests).Count; $ti++) {
      $tEntry = @($p.tests)[$ti]
      $tokens["tests.$ti.label"]  = if ($tEntry.label)  { $tEntry.label }  else { '' }
      $tokens["tests.$ti.result"] = if ($tEntry.result) { $tEntry.result } else { '' }
    }
  }

  # evidence-indexed tokens: {{product.evidence.N.label}} / {{product.evidence.N.url}}.
  if ($p.evidence -is [array]) {
    for ($ei = 0; $ei -lt @($p.evidence).Count; $ei++) {
      $eEntry = @($p.evidence)[$ei]
      $tokens["evidence.$ei.label"] = if ($eEntry.label) { $eEntry.label } else { '' }
      $tokens["evidence.$ei.url"]   = if ($eEntry.url)   { $eEntry.url }   else { '' }
    }
  }

  # proofStrip — typed status + version + platform + tests + verification dimension summary
  $pills = @()
  $pills += "<span class=`"proof-pill`"><strong>Status</strong> $(Html-Attr $tokens['statusLabel'])</span>"
  $ver = if ($tokens['versionLabel']) { Html-Attr $tokens['versionLabel'] } else { '&mdash;' }
  $pills += "<span class=`"proof-pill`"><strong>Version</strong> $ver</span>"
  if ($canVer -and $canVer -ne $pubVer) {
    # K5 rule 6: the product's single candidate wording (A-11), never "Next".
    $candidateStatus = if (-not [string]::IsNullOrWhiteSpace([string]$p.candidateStatus)) { [string]$p.candidateStatus } elseif ($p.presentation -and -not [string]::IsNullOrWhiteSpace([string]$p.presentation.candidateStatus)) { [string]$p.presentation.candidateStatus } else { '' }
    if ($candidateStatus) { $pills += "<span class=`"proof-pill`">$(Html-Attr $candidateStatus)</span>" }
    else { $pills += "<span class=`"proof-pill`"><strong>$(Html-Attr (StateWord 'candidatePill'))</strong> v$(Html-Attr $canVer)</span>" }
  }
  $pills += "<span class=`"proof-pill`"><strong>Platform</strong> $(Html-Attr $tokens['platform'])</span>"
  if ($tokens['testStatus']) {
    $pills += "<span class=`"proof-pill`"><strong>Tests</strong> $(Html-Attr $tokens['testStatus'])</span>"
  }
  $pills += "<span class=`"proof-pill`"><strong>Proof</strong> $(Html-Attr $tokens['proofStatus'])</span>"
  if ($tokens['lastVerified']) {
    $pills += "<span class=`"proof-pill`"><strong>$(Html-Attr (StateWord 'releaseReportStamp'))</strong> $(Html-Attr $tokens['lastVerified'])</span>"
  }
  $tokens['proofStrip'] = "<div class=`"proof-strip`">" + ($pills -join "`n          ") + "</div>"

  # downloadBlock — derive from canonical artifact if available, else legacy fields
  $dlUrl = if ($tokens['artifactDownloadUrl']) { $tokens['artifactDownloadUrl'] } else { $p.downloadUrl }
  $commerceModule = @($script:allProductModules | Where-Object { $_.id -eq $p.id } | Select-Object -First 1)[0]
  $commerceStatus = if ($commerceModule -and $commerceModule.commerce) { [string]$commerceModule.commerce.status } else { '' }
  $commerceSlug = $commerceStatus.ToLowerInvariant().Replace('_','-')
  $commerceLabel = if ($commerceModule -and $commerceModule.commerce) { [string]$commerceModule.commerce.label } else { '' }
  if ($commerceStatus -eq 'WITHDRAWN') {
    $commerceLabel = 'UNAVAILABLE ' + [char]0x00B7 + ' WITHDRAWN'
  } elseif ($commerceStatus -eq 'PAID' -and -not [string]::IsNullOrWhiteSpace([string]$commerceModule.commerce.price)) {
    $commerceLabel = [string]$commerceModule.commerce.price
  }
  $commerceBadge = if ($commerceLabel) { '<span class="product-commerce-label" data-commerce="' + (Html-Attr $commerceSlug) + '">' + (Html-Text $commerceLabel) + '</span>' } else { '' }
  if ($p.presentation.downloadUnavailable -or [string]::IsNullOrWhiteSpace($dlUrl)) {
    $mutedLabel = if ($p.presentation.downloadUnavailable) { 'Downloads currently unavailable' }
                  elseif (-not [string]::IsNullOrWhiteSpace($p.disabledDownloadLabel)) { $p.disabledDownloadLabel }
                  elseif ($p.state -eq 'proof') { 'No public build yet' }
                  else { 'Coming soon' }
    $tokens['downloadBlock'] = $commerceBadge + "<span class=`"button button-muted`" aria-disabled=`"true`">$(Html-Attr $mutedLabel)</span>"
  } else {
    $url = Html-Attr $dlUrl
    $label = if ($p.downloadLabel) { $p.downloadLabel } else { 'Download' }
    $extAttr = ''
    $dlAttr = ''
    if (IsExternalUrl $url) { $extAttr = ' target="_blank" rel="noopener"' }
    if (IsFileDownload $url) { $dlAttr = ' download' }
    $tokens['downloadBlock'] = $commerceBadge + "<a class=`"button button-primary`" href=`"$url`"$extAttr$dlAttr>$(Html-Attr $label)</a>"
    $sha256Link = if ($tokens['artifactSha256Url']) { $tokens['artifactSha256Url'] } else { $p.sha256Url }
    if (-not [string]::IsNullOrWhiteSpace($sha256Link)) {
      $tokens['downloadBlock'] += " <a class=`"button button-secondary`" href=`"$(Html-Attr $sha256Link)`" target=`"_blank`" rel=`"noopener`">SHA-256</a>"
    }
  }

  # hashBlock — full primary artifact SHA-256 with copy control wrapper
  $primarySha = if ($tokens['artifactSha256']) { $tokens['artifactSha256'] } else { $p.sha256 }
  if (-not [string]::IsNullOrWhiteSpace($primarySha)) {
    $platform = PlatformLabel $p
    $verificationNote = if ($platform -like '*Android*') {
      "<p class=`"note`">Desktop verification: <code class=`"inline`">Get-FileHash `".\$(Html-Attr $tokens['artifactFilename'])`" -Algorithm SHA256</code> (Phone-native verification guidance is being prepared on the <a href=`"/support/#android`" class=`"text-link`">support hub</a>)</p>"
    } else {
      "<p class=`"note`">Windows verification: <code class=`"inline`">Get-FileHash `".\$(Html-Attr $tokens['artifactFilename'])`" -Algorithm SHA256</code></p>"
    }
    $shaEsc = Html-Attr $primarySha
    $tokens['hashBlock'] = @"
<div class="code-block sha256-block" data-sha256="$shaEsc">
  <code class="sha256-value">$shaEsc</code>
  <button type="button" class="sha256-copy" aria-label="Copy SHA-256" title="Copy SHA-256">Copy</button>
</div>
$verificationNote
"@
  } else {
    $tokens['hashBlock'] = ''
  }

  # releaseNoteBlock
  if (-not [string]::IsNullOrWhiteSpace($p.releaseNote)) {
    $tokens['releaseNoteBlock'] = "<p class=`"note`">$(Html-Attr $p.releaseNote)</p>"
  } else {
    $tokens['releaseNoteBlock'] = ''
  }

  # limits as HTML (for optional product-page token)
  if ($p.limits -and $p.limits.Count -gt 0) {
    $limItems = $p.limits | ForEach-Object { "<li>$(Html-Attr $_)</li>" }
    $tokens['limitsBlock'] = "<ul class=`"limits-list`">" + ($limItems -join '') + "</ul>"
  } else {
    $tokens['limitsBlock'] = ''
  }

  return $tokens
}

# Tokens whose values are generated markup — they are built by this script and
# already escape their dynamic leaves. Every other token value is untrusted
# dynamic state and is HTML-escaped at interpolation (attribute-safe set).
$script:MarkupProductTokens = @('proofStrip','downloadBlock','hashBlock','releaseNoteBlock','limitsBlock','markSvg','withdrawalNotice')

# Apply {{product.X}} substitution to a string given a tokens hashtable
function Replace-ProductTokens($text, $tokens, [switch]$Strict) {
  foreach ($key in $tokens.Keys) {
    $v = [string]$tokens[$key]
    if ($script:MarkupProductTokens -notcontains $key) { $v = Html-Attr $v }
    $text = $text -replace [regex]::Escape("{{product.$key}}"), $v
  }
  # On a page bound to a product, an unresolved token is a defect, not a blank.
  # Silently stripping it would delete published evidence — a mistyped
  # {{product.artifacts.1.sha256}} would render an empty checksum block and the
  # build would still report success.
  if ($Strict) {
    $leftover = @([regex]::Matches($text, '\{\{product\.[^}]+\}\}') |
                  ForEach-Object { $_.Value } | Select-Object -Unique)
    if ($leftover.Count -gt 0) {
      throw "Unresolved product token(s) on a bound product page: $($leftover -join ', '). Known tokens: $((($tokens.Keys | Sort-Object) -join ', '))"
    }
  }
  # Strip any leftover product tokens (e.g. on non-product pages)
  $text = $text -replace '\{\{product\.[^}]+\}\}', ''
  return $text
}

# ─────────────────────────────────────────────────────────────────────────────
# Build nav links + footer products
# ─────────────────────────────────────────────────────────────────────────────
function Build-NavLinks($activeId) {
  if ($activeId -eq 'software') { $activeId = 'products' }
  if ($activeId -in @('proof','receipts')) { $activeId = 'proof-standard' }
  if ($activeId -eq 'truth' -or $activeId -like 'truth-files-*') { $activeId = 'truth-files' }
  # Product pages map to the "products" nav item
  $productIds = @()
  foreach ($p in $allProductState) { $productIds += $p.id }
  if ($productIds -contains $activeId) { $activeId = 'products' }

  $links = @()
  foreach ($item in $manifest.nav) {
    $cur = ''
    if ($item.id -eq $activeId) { $cur = ' aria-current="page"' }
    $links += "<a href=`"$(Html-Attr $item.href)`"$cur>$(Html-Attr $item.label)</a>"
  }
  return ($links -join "`n        ")
}

function Build-FooterProducts {
  $items = @(); $history = @()
  foreach ($p in $allProductState) {
    $footerName = if ($p.homeName) { $p.homeName } else { $p.name }
    if ($PortfolioReview -and $p.id -in @($script:portfolioReviewSlots.unfeaturedIds)) {
      $history += "<li><a href=`"$(Html-Attr $p.route)`">Historical record — $(Html-Attr $footerName)</a></li>"
      continue
    }
    $items += "<li><a href=`"$(Html-Attr $p.route)`">$(Html-Attr $footerName)</a></li>"
  }
  if ($PortfolioReview) {
    $items += '<li><a href="/software/#portfolio-hardline-zero">Hardline Zero</a></li>'
    $items += '<li><a href="/software/#portfolio-crosspoint">CrossPoint</a></li>'
    $items += '<li><a href="/software/#portfolio-proof-foundry-app">Proof Foundry App</a></li>'
    $items += $history
  }
  return ($items -join "`n          ")
}

function Build-ReviewDoors {
  $items = @()
  foreach ($m in ($productRegistry | Where-Object { $_.visibility -eq 'visible' } | Sort-Object { if ($_.homepage.order) { [int]$_.homepage.order } else { [int]$_.order } })) {
    if ($m.id -in @($script:portfolioReviewSlots.unfeaturedIds)) { continue }
    $joint = Get-FoundryJoint $m.id ('home-' + $m.id)
    $purpose = if ($m.id -eq 'reality-gate') { 'Keep execution tied to the project.' } else { [string]$m.card.tagline }
    $items += '<a class="foundry-door foundry-connection door-' + $m.id + '" href="' + (Html-Attr $m.route) + '" data-world-link="' + (Html-Attr $m.id) + '"><span class="door-mechanism" data-joint="' + $m.id + '">' + $joint + '</span><span class="door-name">' + (Html-Text $m.brand.name) + '</span><span class="door-purpose">' + (Html-Text $purpose) + '</span><span class="door-arrow" aria-hidden="true">↗</span></a>'
  }
  return ($items -join '')
}

function Render-ProductCard($p, $cardTemplate, [bool]$catalogMode = $false) {
  $t = ProductTokens $p
  $module = @($productRegistry | Where-Object { $_.id -eq $p.id }) | Select-Object -First 1
  if ($module.schemaVersion -eq 2 -and $module.card) {
    if ($module.card.tagline) { $t['valueLine'] = [string]$module.card.tagline }
    if ($module.card.summary) { $t['moduleSummary'] = [string]$module.card.summary }
    if ($module.card.media) { $t['cardImage'] = [string]$module.card.media }
    if ($module.card.mediaAlt) { $t['cardImageAlt'] = [string]$module.card.mediaAlt }
    if ($module.brand.name) { $t['homeName'] = [string]$module.brand.name }
  }
  if ($module.brand.mark) { $t['markSvg'] = '<img class="card-product-mark" src="' + (Html-Attr $module.brand.mark) + '" alt="" aria-hidden="true" width="42" height="42"/>' }
  if ($module.theme.accent) {
    $themeParts=@('--product-accent:' + [string]$module.theme.accent)
    if ($module.theme.accentSecondary) { $themeParts += '--product-accent-2:' + [string]$module.theme.accentSecondary }
    $t['moduleCardTheme'] = $themeParts -join ';'
  }
  if ($module.taxonomy.category) { $t['moduleCategory'] = [string]$module.taxonomy.category }
  if ($module.homepage.sceneFamily) { $t['moduleSceneFamily'] = [string]$module.homepage.sceneFamily }
  if ($module.taxonomy.jobs) {
    $t['moduleJobs'] = (@($module.taxonomy.jobs) -join ', ')
    $t['moduleJobKeys'] = (@($module.taxonomy.jobs) -join '|')
  }
  $card = $cardTemplate.Replace('<!-- @card-preview-source -->', (Build-PreviewWebpSource $t['cardImage']))
  # cardVersionLabel is substituted before versionLabel would be, and the token
  # names are distinct, so ordering here is incidental rather than load-bearing.
  foreach ($key in @(
    'homeName','name','route','state','statusLabel','summary','cardSummary','statusLine','markSvg','id','meta','cta',
    'visitorStatusLabel','visitorStatusSlug','groupId','cardVersionLabel','cardDetailLine','cardCtaHref',
    'moduleSummary','moduleCategory','moduleJobs','moduleJobKeys','moduleCardTheme','moduleSceneFamily',
    'cardProofHref','valueLine','cardImage','cardImageAlt','cardImageWidth','cardImageHeight','cardCta','platform'
  )) {
    $v = [string]$t[$key]
    if ($script:MarkupProductTokens -notcontains $key) { $v = Html-Attr $v }
    $card = $card -replace [regex]::Escape("{{$key}}"), $v
  }
  # Optional card regions collapse rather than rendering an empty element, so a
  # product without a detail line does not leave a blank row in the card.
  if ([string]::IsNullOrWhiteSpace($t['cardDetailLine'])) {
    $card = $card -replace '(?s)<!--\s*@if-detail\s*-->.*?<!--\s*@end-detail\s*-->', ''
  } else {
    $card = $card -replace '<!--\s*@if-detail\s*-->', '' -replace '<!--\s*@end-detail\s*-->', ''
  }
  if ([string]::IsNullOrWhiteSpace($t['cardVersionLabel'])) {
    $card = $card -replace '(?s)<!--\s*@if-version\s*-->.*?<!--\s*@end-version\s*-->', ''
  } else {
    $card = $card -replace '<!--\s*@if-version\s*-->', '' -replace '<!--\s*@end-version\s*-->', ''
  }
  # A withdrawn product is a record, not a choice: it gets no Compare control.
  if ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN') {
    $card = $card -replace '(?s)<!--\s*@if-compare\s*-->.*?<!--\s*@end-compare\s*-->', ''
  } else {
    $card = $card -replace '<!--\s*@if-compare\s*-->', '' -replace '<!--\s*@end-compare\s*-->', ''
  }
  if ($catalogMode -and $module.commerce) {
    $statusSlug = ([string]$module.commerce.status).ToLowerInvariant().Replace('_','-')
    $commerceBadge = '<p class="card-commerce" data-commerce="' + (Html-Attr $statusSlug) + '">' + (Html-Text $module.commerce.label) + '</p>'
    $card = $card.Replace('<!-- @commerce-badge -->', $commerceBadge)
  } else {
    $card = $card.Replace('<!-- @commerce-badge -->', '')
  }
  return $card
}

# Emits the cards for one homepage group. Membership is derived from product
# availability (a public release exists) via manifest productGroups, so a product
# can never be hand-placed into a group that contradicts its release facts, and a
# product with a public release is never presented as unreleased just because its
# newest candidate is not out yet.
function Build-ProductCards($groupId, [bool]$includeFeatured = $false, [bool]$catalogMode = $false) {
  $cardTemplate = Read-File (Join-Path $partialsDir 'product-card.html')
  $cards = @()
  $cardProducts = @($allProductState)
  if ($catalogMode) {
    $cardProducts = @($productRegistry | Sort-Object { [double]$_.order } | ForEach-Object {
      $moduleId = [string]$_.id
      @($allProductState | Where-Object { $_.id -eq $moduleId } | Select-Object -First 1)
    } | Where-Object { $null -ne $_ })
  }
  foreach ($p in $cardProducts) {
    if ($PortfolioReview -and ($p.id -in @($script:portfolioReviewSlots.unfeaturedIds) -or $p.id -in @($script:portfolioReviewSlots.systemIds))) { continue } # editorial placement is separate from release availability
    $module = @($productRegistry | Where-Object { $_.id -eq $p.id }) | Select-Object -First 1
    if ($module.placement -and $module.placement.catalog -eq $false) { continue }
    if ($groupId -and (ProductGroupId $p) -ne $groupId) { continue }
    $cards += (Render-ProductCard $p $cardTemplate $catalogMode)
  }
  return ($cards -join "`n`n          ")
}

function Get-CatalogProductState {
  $result = @()
  foreach ($p in $allProductState) {
    if ($PortfolioReview -and ($p.id -in @($script:portfolioReviewSlots.unfeaturedIds) -or $p.id -in @($script:portfolioReviewSlots.systemIds))) { continue }
    $module = @($productRegistry | Where-Object { $_.id -eq $p.id }) | Select-Object -First 1
    if (-not $module.placement -or $module.placement.catalog -ne $false) { $result += $p }
  }
  return @($result)
}

# One group section: heading, note, and grid. Emitted only when the group has
# members, so an empty category cannot publish a heading with nothing under it.
function Build-ProductGroupSections {
  $sections = @()
  $catalogState = @(Get-CatalogProductState)
  foreach ($g in @($manifest.productGroups)) {
    $members = @($catalogState | Where-Object { -not $_.featured -and (ProductGroupId $_) -eq $g.id })
    if ($members.Count -eq 0) { continue }
    $cards = Build-ProductCards $g.id
    $count = $members.Count
    $countWord = if ($count -eq 1) { '1 product' } else { "$count products" }
    $sections += @"
<section class="product-group product-group-$(Html-Attr $g.id)" aria-labelledby="group-$(Html-Attr $g.id)-title">
        <div class="group-head">
          <h3 id="group-$(Html-Attr $g.id)-title" class="group-title">$(Html-Attr $g.label)</h3>
          <p class="group-note">$(Html-Attr $g.note)</p>
          <p class="group-count">$countWord</p>
        </div>
        <div class="products-grid">
          $cards
        </div>
      </section>
"@
  }
  return ($sections -join "`n`n      ")
}

# A concrete, derived statement of how much real software exists. Two separate
# facts, each counted from its own source of truth:
#   - downloads ready today = a served artifact exists (downloadUrl non-empty)
#   - products with a public release = release.publicVersion non-empty
# These differ on purpose: a public release can remain real even when its
# download is unavailable. Counting both from the same predicate would erase
# that distinction.
function Build-CatalogSummary {
  $visible     = @(Get-CatalogProductState)
  $downloadable = @($visible | Where-Object { -not $_.presentation.downloadUnavailable -and -not [string]::IsNullOrWhiteSpace($_.downloadUrl) })
  $released     = @($visible | Where-Object { $_.release -and -not [string]::IsNullOrWhiteSpace("$($_.release.publicVersion)") })
  $total        = $visible.Count
  $dot = [char]0x00B7
  $parts = @()
  if ($downloadable.Count -gt 0) {
    $noun = if ($downloadable.Count -eq 1) { 'download' } else { 'downloads' }
    $parts += "<strong>$($downloadable.Count)</strong> $noun ready today"
  }
  if ($released.Count -gt 0) {
    $parts += "<strong>$($released.Count)</strong> of $total products have a public release"
  }
  return ($parts -join " $dot ")
}

function Get-StudioPortfolioEntries {
  $eligible = @()
  foreach ($module in $productRegistry) {
    if ($module.lifecycle -ne 'public-eligible' -or $module.visibility -ne 'visible') { continue }
    if (-not $module.homepage -or $module.homepage.role -ne 'studioPortfolio' -or $module.homepage.visibility -ne 'visible') { continue }
    $p = $productStateSource.Get($module.id)
    if (-not $p -or -not $p.visible -or $p.release.releaseStatus -ne 'PUBLIC_RELEASE') { continue }
    $eligible += [PSCustomObject]@{ Module=$module; Product=$p; Order=[int]$module.homepage.order }
  }
  return @($eligible | Sort-Object Order, { [int]$_.Module.order })
}

function Get-StudioWithdrawnEntries {
  $withdrawn = @()
  foreach ($module in $productRegistry) {
    if ($module.lifecycle -ne 'public-eligible' -or $module.visibility -ne 'visible') { continue }
    if (-not $module.homepage -or $module.homepage.role -ne 'studioPortfolio' -or $module.homepage.visibility -ne 'visible') { continue }
    $p = $productStateSource.Get($module.id)
    if (-not $p -or -not $p.visible -or $p.release.releaseStatus -ne 'WITHDRAWN') { continue }
    $withdrawn += [PSCustomObject]@{ Module=$module; Product=$p; Order=[int]$module.homepage.order }
  }
  return @($withdrawn | Sort-Object Order, { [int]$_.Module.order })
}

function Get-HomepageStatus($product, $tokens) {
  if ($product.release -and $product.release.releaseStatus -eq 'WITHDRAWN') {
    $former = if ($product.release.withdrawnVersion) { "v$($product.release.withdrawnVersion)" } else { 'Former release' }
    return "Withdrawn $former · downloads currently unavailable"
  }
  $status = if ($product.state -eq 'pilot') { [string]$tokens.statusLabel } else { 'Public' }
  if ($tokens.publicVersion) { $status += ' v' + [string]$tokens.publicVersion }
  if ($tokens.companionPublicVersionLabel) { $status += ' · Android companion ' + [string]$tokens.companionPublicVersionLabel }
  return $status
}

function Build-HomepageShelf {
  # CP-0189 placement contract: the approved ledger homepage is a fixed editorial
  # composition. The single data-driven surface is this bounded shelf inside
  # home-orientation — modules opt in with homepage.slot='shelf'. The role/tier/
  # presentation vocabulary drives the studio portfolio/directory surfaces, not
  # this page; hidden-withdrawn lifecycle states never render a download claim.
  # At most four entries; the build refuses a larger set rather than silently
  # truncating the approved composition.
  $entries = @()
  foreach ($module in $productRegistry) {
    if ($module.lifecycle -ne 'public-eligible' -or $module.visibility -ne 'visible') { continue }
    if (-not $module.homepage -or $module.homepage.visibility -eq 'hidden' -or [string]$module.homepage.slot -ne 'shelf') { continue }
    $p = $productStateSource.Get($module.id)
    if (-not $p -or -not $p.visible) { continue }
    $entries += [PSCustomObject]@{ Module=$module; Product=$p; Order=[int]$module.homepage.order }
  }
  $entries = @($entries | Sort-Object Order, { [int]$_.Module.order })
  if (-not $entries.Count) { return '' }
  if ($entries.Count -gt 4) { throw "Homepage shelf holds at most 4 entries; found $($entries.Count)" }
  $items = @()
  foreach ($entry in $entries) {
    $module=$entry.Module; $p=$entry.Product
    $name = if ($p.homeName) { $p.homeName } else { $p.name }
    $image = if ($module.card.media) { $module.card.media } else { $module.hero.media.src }
    $alt = if ($module.card.mediaAlt) { $module.card.mediaAlt } else { $module.hero.media.alt }
    $headline = if ($module.homepage.jobLabel) { $module.homepage.jobLabel } elseif ($module.card.tagline) { $module.card.tagline } else { $module.hero.headline }
    $tokens = ProductTokens $p
    $homeStatus = Get-HomepageStatus $p $tokens
    $noteHtml = if ($module.homepage.mediaDisclosure) { '<span class="home-shelf-note">' + (Html-Text $module.homepage.mediaDisclosure) + '</span>' } else { '' }
    $items += @"
<li><a class="home-shelf-entry" href="$(Html-Attr $module.route)" data-product="$(Html-Attr $module.id)">
<img class="home-shelf-media" src="$(Html-Attr $image)" alt="$(Html-Attr $alt)" width="96" height="72" loading="lazy" decoding="async"/>
<span class="home-shelf-copy"><strong>$(Html-Text $name)</strong><span>$(Html-Text $headline)</span><span class="home-shelf-status">$(Html-Text $tokens.platform) · $(Html-Text $homeStatus)</span>$noteHtml</span>
<span class="home-shelf-arrow" aria-hidden="true">↗</span></a></li>
"@
  }
  return '<aside class="home-shelf" aria-label="New in the directory"><p class="home-shelf-label"><span class="kicker">New in the directory</span></p><ul class="home-shelf-list">' + "`n" + ($items -join "`n") + "`n</ul></aside>"
}

function Get-StudioEvidenceCandidate {
  $candidates = @()
  foreach ($entry in Get-StudioPortfolioEntries) {
    $module = $entry.Module; $product = $entry.Product
    if (-not ($module.homepage.evidencePriority -is [int] -or $module.homepage.evidencePriority -is [long])) { continue }
    if ($product.release.releaseStatus -ne 'PUBLIC_RELEASE' -or [string]::IsNullOrWhiteSpace([string]$product.release.publicVersion)) { continue }
    if ($product.verification.status -ne 'VERIFIED' -or $product.presentation.downloadUnavailable -or [string]::IsNullOrWhiteSpace([string]$product.downloadUrl)) { continue }
    if ([string]$product.sha256 -notmatch '^[a-fA-F0-9]{64}$' -or [string]::IsNullOrWhiteSpace([string]$product.sha256Url)) { continue }
    $artifact = @($product.artifacts | Where-Object { $_.downloadUrl -eq $product.downloadUrl -and $_.sha256 -eq $product.sha256 }) | Select-Object -First 1
    if (-not $artifact -or [string]::IsNullOrWhiteSpace([string]$artifact.filename) -or -not $module.card.media) { continue }
    $candidates += [PSCustomObject]@{ Entry=$entry; Artifact=$artifact; Priority=[int]$module.homepage.evidencePriority; VerifiedAt=[string]$product.verification.verifiedAt }
  }
  return @($candidates | Sort-Object -Property @{Expression='Priority';Descending=$false},@{Expression='VerifiedAt';Descending=$true})
}

function Build-StudioEvidence {
  $candidates = @(Get-StudioEvidenceCandidate)
  if ($candidates.Count -eq 0) { return '' }
  $candidate = $candidates[0]
  $module = $candidate.Entry.Module; $product = $candidate.Entry.Product
  $name = if ($product.homeName) { [string]$product.homeName } else { [string]$product.name }
  $proofId = 'receipt-' + [string]$module.id
  $verifiedAt = [string]$product.verification.verifiedAt
  $verifiedLabel = IsoDateLabel $verifiedAt
  return @"
<aside class="studio-evidence" aria-label="Selected public release evidence">
  <span class="studio-evidence-label">FROM THE PUBLIC RECORD</span>
  <h3>$(Html-Text $name) <span>v$(Html-Text $product.release.publicVersion)</span></h3>
  <p>This public release has a SHA-256 check on record. Read the receipt for its qualification and limits.</p>
  <div class="studio-evidence-facts"><span>HASH VERIFIED</span><time datetime="$(Html-Attr $verifiedAt)">$(Html-Text $verifiedLabel)</time></div>
  <a class="studio-evidence-link" href="/proof/#$(Html-Attr $proofId)">Inspect this release record $(StudioArrowSvg)</a>
</aside>
"@
}

function StudioArrowSvg {
  return '<svg class="ui-arrow" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="M3 13 13 3M5 3h8v8"/></svg>'
}

function Build-StudioPortfolio {
  $tabs = @()
  $cards = @()
  foreach ($entry in Get-StudioPortfolioEntries) {
    $module = $entry.Module; $product = $entry.Product
    $name = if ($product.homeName) { [string]$product.homeName } else { [string]$product.name }
    $image = [string]$module.card.media; $alt = [string]$module.card.mediaAlt
    $tagline = if ($module.card.tagline) { [string]$module.card.tagline } else { [string]$module.hero.lede }
    $jobHtml = if ($module.homepage.jobLabel) { '<span class="studio-product-tab-job">' + (Html-Text ([string]$module.homepage.jobLabel)) + '</span>' } else { '' }
    $tokens = ProductTokens $product
    $status = Get-HomepageStatus $product $tokens
    $accent = if ($module.theme.accent) { [string]$module.theme.accent } else { '#d6bd91' }
    $accent2 = if ($module.theme.accentSecondary) { [string]$module.theme.accentSecondary } else { $accent }
    $mediaNote = if ($module.homepage.mediaDisclosure) { [string]$module.homepage.mediaDisclosure } elseif ($module.hero.media.caption) { [string]$module.hero.media.caption } else { [string]$alt }
    $downloadAvailable = $product.release.releaseStatus -eq 'PUBLIC_RELEASE' -and -not $product.presentation.downloadUnavailable -and -not [string]::IsNullOrWhiteSpace([string]$product.downloadUrl)
    $primaryArtifact = @($product.artifacts | Where-Object { $_.downloadUrl -eq $product.downloadUrl -and $_.sha256 -eq $product.sha256 } | Select-Object -First 1)[0]
    $artifactPlatform = if ($primaryArtifact -and -not [string]::IsNullOrWhiteSpace([string]$primaryArtifact.platform)) { [string]$primaryArtifact.platform } else { '' }
    $commerceStatus = if ($module.commerce) { [string]$module.commerce.status } else { '' }
    $commerceLabel = ''
    if ($downloadAvailable -and $commerceStatus -eq 'FREE') {
      $commerceLabel = if ($module.commerce.label) { [string]$module.commerce.label } else { 'Free download' }
      if ($artifactPlatform) { $commerceLabel += ' ' + [char]0x00B7 + ' ' + $artifactPlatform }
    } elseif ($downloadAvailable -and $commerceStatus -eq 'PAID') {
      $commerceLabel = if (-not [string]::IsNullOrWhiteSpace([string]$module.commerce.price)) { [string]$module.commerce.price } else { [string]$module.commerce.label }
    }
    $commerceSlug = if ($commerceStatus) { $commerceStatus.ToLowerInvariant().Replace('_','-') } else { '' }
    $commercePlatformAttr = if ($artifactPlatform) { ' data-platform="' + (Html-Attr $artifactPlatform) + '"' } else { '' }
    $commerceHtml = if ($commerceLabel) { '<p class="studio-product-state studio-product-commerce" data-commerce="' + (Html-Attr $commerceSlug) + '"' + $commercePlatformAttr + '>' + (Html-Text $commerceLabel) + '</p>' } else { '' }
    $actionHref = [string]$module.route
    $actionLabel = if ($downloadAvailable) { "View $name" } else { 'Explore product' }
    $ordinal = '{0:00}' -f ($tabs.Count + 1)
    $tabId = 'studio-tab-' + [string]$module.id
    $panelId = 'studio-panel-' + [string]$module.id
    $isFirst = $tabs.Count -eq 0
    $selected = if ($isFirst) { 'true' } else { 'false' }
    # Keep every product-page link keyboard reachable before enhancement.
    $tabIndex = '0'
    $hiddenAttr = if ($isFirst) { '' } else { ' hidden' }
    $loading = if ($isFirst) { 'eager' } else { 'lazy' }
    $tabs += @"
<a class="studio-product-tab" id="$(Html-Attr $tabId)" href="$(Html-Attr $module.route)" role="tab" aria-controls="$(Html-Attr $panelId)" aria-selected="$selected" tabindex="$tabIndex" data-home-tab="$(Html-Attr $module.id)"><span class="studio-product-number">$ordinal</span><span class="studio-product-tab-copy"><span class="studio-product-tab-name">$(Html-Text $name)</span>$jobHtml</span><span class="studio-product-tab-cue" aria-hidden="true"></span></a>
"@
    $cards += @"
<article class="studio-product-card" data-module="$(Html-Attr $module.id)" data-home-role="$(Html-Attr $module.homepage.tier)" data-composition="$(Html-Attr $module.homepage.composition)" data-presentation="$(Html-Attr $module.homepage.presentation)" data-scene-family="$(Html-Attr $module.homepage.sceneFamily)" id="$(Html-Attr $panelId)" role="tabpanel" aria-labelledby="$(Html-Attr $tabId)" tabindex="0" style="--product-accent:$(Html-Attr $accent);--product-accent-2:$(Html-Attr $accent2)"$hiddenAttr>
  <a class="studio-product-media" href="$(Html-Attr $module.route)" aria-label="Explore $(Html-Attr $name)"><img src="$(Html-Attr $image)" alt="$(Html-Attr $alt)" loading="$loading" decoding="async"/><span class="studio-media-note">$(Html-Text $mediaNote)</span></a>
  <div class="studio-product-copy"><div class="studio-product-eyebrow"><span>$(Html-Text $module.taxonomy.category)</span><span>$(Html-Text $tokens.platform)</span></div><h3>$(Html-Text $name)</h3><p>$(Html-Text $tagline)</p><p class="studio-product-state">$(Html-Text $status)</p>$commerceHtml<a class="studio-product-open" href="$(Html-Attr $actionHref)">$(Html-Text $actionLabel) $(StudioArrowSvg)</a></div>
</article>
"@
  }
  return '<div class="studio-product-tabs" role="tablist" aria-label="Choose a tool">' + ($tabs -join "`n") + '</div><div class="studio-product-preview">' + ($cards -join "`n") + '</div>'
}

function Build-StudioWithdrawn {
  $entries = @(Get-StudioWithdrawnEntries)
  if ($entries.Count -eq 0) { return '' }
  $cards = @()
  foreach ($entry in $entries) {
    $module = $entry.Module; $product = $entry.Product
    $name = if ($product.homeName) { [string]$product.homeName } else { [string]$product.name }
    $accent = if ($module.theme.accent) { [string]$module.theme.accent } else { '#d6bd91' }
    $cards += @"
<article class="studio-withdrawn-product" data-module="$(Html-Attr $module.id)" data-scene-family="$(Html-Attr $module.homepage.sceneFamily)" style="--product-accent:$(Html-Attr $accent)">
  <div class="studio-withdrawn-copy"><span class="studio-withdrawn-state">Withdrawn · no current public release</span><h3>$(Html-Text $name)</h3><p>No public download is available.</p></div>
  <a class="studio-withdrawn-link" href="$(Html-Attr $module.route)">Read the withdrawal record $(StudioArrowSvg)</a>
</article>
"@
  }
  return @"
<aside class="studio-withdrawn" aria-label="Withdrawn work">
  <div class="studio-withdrawn-list">$($cards -join "`n")</div>
</aside>
"@
}

function Get-PublicCatalogCount { return @(Get-CatalogProductState).Count }

function Build-TrustStrip {
  $items = @()
  foreach ($ts in @($manifest.trustStrip)) {
    $items += @"
<li class="trust-item">
            <span class="trust-label">$(Html-Attr $ts.label)</span>
            <span class="trust-note">$(Html-Attr $ts.note)</span>
          </li>
"@
  }
  return ($items -join "`n          ")
}

function Build-ProofRegistry {
  # Emit a canonical, machine-readable proof registry as a PowerShell object.
  $entries = @()
  foreach ($p in $allProductState) {
    $pubVer = if ($p.release -and $p.release.publicVersion) { $p.release.publicVersion } else { $p.version }
    $canVer = if ($p.release -and $p.release.candidateVersion) { $p.release.candidateVersion } else { $null }
    $primaryArtifact = $null
    if ($p.artifacts) {
      foreach ($a in $p.artifacts) { if (-not [string]::IsNullOrWhiteSpace($a.sha256) -or $a.downloadUrl) { $primaryArtifact = $a; break } }
    }
    if (-not $primaryArtifact -and ($p.sha256 -or $p.downloadUrl)) {
      $primaryArtifact = @{ filename = $null; sha256 = $p.sha256; downloadUrl = $p.downloadUrl; sha256Url = $p.sha256Url; signingStatus = 'UNSIGNED'; platform = $p.platform; distType = $p.distType }
    }

    # [ordered] throughout: a plain @{} is an unordered hashtable, and ConvertTo-Json
    # emits its keys in enumeration order, which PowerShell varies between processes.
    # That made two consecutive builds of the same manifest produce byte-different
    # JSON (455 of 476 lines moved), defeating diffing, content hashing and any
    # consumer that caches the registry by digest.
    $artifactEntries = @()
    if ($p.artifacts) {
      foreach ($a in $p.artifacts) {
        $artifactEntries += [ordered]@{
          filename      = $a.filename
          sizeBytes     = $a.sizeBytes
          sha256        = $a.sha256
          downloadUrl   = $a.downloadUrl
          sha256Url     = $a.sha256Url
          signingStatus = $a.signingStatus
          platform      = $a.platform
          distType      = $a.distType
        }
      }
    } elseif ($p.sha256 -or $p.downloadUrl) {
      $artifactEntries += [ordered]@{
        filename      = $primaryArtifact.filename
        sizeBytes     = $null
        sha256        = $p.sha256
        downloadUrl   = $p.downloadUrl
        sha256Url     = $p.sha256Url
        signingStatus = 'UNSIGNED'
        platform      = $p.platform
        distType      = $p.distType
      }
    }

    $evidenceEntries = @()
    if ($p.evidence) {
      foreach ($e in $p.evidence) {
        if ($e.url) { $evidenceEntries += [ordered]@{ label = $e.label; url = $e.url } }
      }
    }
    if ($p.proofLinks -and $p.proofLinks.Count -gt 0) {
      foreach ($link in $p.proofLinks) {
        if ($link) {
          $base = $link -split '/' | Select-Object -Last 1
          $evidenceEntries += [ordered]@{ label = $base; url = $link }
        }
      }
    }

    # K5: derived inputs the inspector mirror needs to read states as /proof/ does.
    $evidenceClassEntry = Get-EvidenceClassMap $p
    $downloadUnavailableEntry = [bool]($p.presentation -and $p.presentation.downloadUnavailable)
    $verificationEntry = if ($p.verification) {
      [ordered]@{
        status              = $p.verification.status
        verifiedAt          = $p.verification.verifiedAt
        verificationType    = if ($p.verification.verificationType) { @($p.verification.verificationType) } else { @() }
        receiptId           = $p.verification.receiptId
        receiptUrl          = $p.verification.receiptUrl
        evidenceClass       = $evidenceClassEntry
        downloadUnavailable = $downloadUnavailableEntry
      }
    } else {
      [ordered]@{ status = 'PENDING'; verifiedAt = $null; verificationType = @(); receiptId = $null; receiptUrl = $null; evidenceClass = $evidenceClassEntry; downloadUnavailable = $downloadUnavailableEntry }
    }

    $entry = [ordered]@{
      id            = $p.id
      name          = $p.name
      displayName   = $p.displayName
      productStatus = $p.productStatus
      release       = [ordered]@{
        publicVersion    = $pubVer
        candidateVersion = $canVer
      releaseStatus    = if ($p.release -and $p.release.releaseStatus) { $p.release.releaseStatus } else { 'UNRELEASED' }
      publishedAt      = if ($p.release -and $p.release.publishedAt) { $p.release.publishedAt } else { $null }
      withdrawnVersion = if ($p.release -and $p.release.withdrawnVersion) { $p.release.withdrawnVersion } else { $null }
      withdrawalReason = if ($p.release -and $p.release.withdrawalReason) { $p.release.withdrawalReason } else { $null }
      }
      platform      = if ($p.platforms -and $p.platforms.Count -gt 0) { @($p.platforms) } else { @($p.platform) }
      route         = $p.route
      artifacts     = $artifactEntries
      verification  = $verificationEntry
      tests         = if ($p.tests) { @($p.tests) } else { @() }
      evidence      = $evidenceEntries
      limits        = if ($p.limits) { @($p.limits) } else { @() }
      summary       = $p.summary
    }
    # Presentation may withhold recorded files (by index). The homepage inspector
    # reads this list here; it cannot read presentation data any other way. An
    # index the record does not list fails the build before any record is written.
    if ($p.presentation -and $p.presentation.PSObject.Properties['unofferedArtifacts']) {
      $recordedCount = @($p.artifacts).Count
      if (@(@($p.presentation.unofferedArtifacts) | Where-Object { -not ($_ -is [int] -or $_ -is [long]) -or [long]$_ -lt 0 -or [long]$_ -ge $recordedCount }).Count -gt 0) {
        throw "[$($p.id)] presentation.unofferedArtifacts names an artifact index the release record does not list (recorded: $recordedCount)"
      }
      $withheldIdx = @(Get-UnofferedArtifactIndexes $p)
      if ($withheldIdx.Count -gt 0) { $entry['unofferedArtifacts'] = [int[]]$withheldIdx }
    }
    $entries += $entry
  }

  return [ordered]@{
    schemaVersion   = if ($script:sharedReleaseTruth) { '1.1.0' } else { '1.0.0' }
    generatedAt     = if ($script:sharedReleaseTruth) { (Get-SourceIdentity).committedAt } else { (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ') }
    canonicalUrl    = $manifest.canonicalUrl
    registryPath    = $manifest.proofRegistryPath
    productCount    = $entries.Count
    products        = $entries
  }
}

# ─────────────────────────────────────────────────────────────────────────────
# H11 public truth surface
#
# /truth/* is the site's versioned, sanitized, deterministic machine-readable
# contract. It is constructed field-by-field from an explicit allowlist — the
# manifest is never serialized wholesale, so future internal fields cannot leak.
# Truth bytes carry no wall-clock data: identity binds to the Git commit/tree,
# and committedAt is the commit timestamp, so the same tree yields the same
# bytes on every build.
# ─────────────────────────────────────────────────────────────────────────────
function Get-SourceIdentity {
  if ($TruthCommit -or $TruthTree -or $TruthCommittedAt) {
    foreach ($pair in @(@('TruthCommit',$TruthCommit), @('TruthTree',$TruthTree), @('TruthCommittedAt',$TruthCommittedAt))) {
      if (-not $pair[1]) { throw "Truth identity override incomplete: -$($pair[0]) missing (all of -TruthCommit, -TruthTree, -TruthCommittedAt are required together)" }
    }
    return [ordered]@{
      commit        = $TruthCommit
      tree          = $TruthTree
      committedAt   = $TruthCommittedAt
    }
  }
  $commit = (& git -C $root rev-parse HEAD 2>$null)
  $tree   = (& git -C $root rev-parse 'HEAD^{tree}' 2>$null)
  $at     = (& git -C $root show -s '--format=%cI' HEAD 2>$null)
  if (-not $commit -or -not $tree -or -not $at -or $commit -notmatch '^[0-9a-f]{40}$') {
    throw "Public truth source identity requires a Git repository (or explicit -TruthCommit/-TruthTree/-TruthCommittedAt overrides). Refusing to publish truth without provable provenance."
  }
  # Local worktree state is deliberately NOT part of the public contract:
  # published truth claims only the committed source identity. Whether a build
  # may deploy from a tracked-dirty tree is enforced at deploy.ps1 preflight,
  # not in public JSON. See schemas/PUBLIC_TRUTH_VERSIONING.md.
  return [ordered]@{
    commit        = $commit
    tree          = $tree
    committedAt   = $at
  }
}

# Fields allowed to leave the manifest into public truth. Anything not listed
# here is internal/presentation and must never reach /truth/*.
$script:PublicTruthSafePattern = 'C:\\|file://|localhost|127\.0\.0\.1|0\.0\.0\.0|::1|api[_-]?key|secret|bearer\s+[A-Za-z0-9]|password|(?i)javascript:|data:|vbscript:'
function Test-PublicTruthSafe([string]$json, [string]$what) {
  if ($json -match $script:PublicTruthSafePattern) {
    throw "Public truth output '$what' contains a private/unsafe pattern (local path, loopback, or credential-like token). Refusing to emit it."
  }
}

function Build-PublicTruthProduct($p, $source) {
  $pubVer  = if ($p.release -and $p.release.publicVersion) { $p.release.publicVersion } else { $null }
  $canVer  = if ($p.release -and $p.release.candidateVersion) { $p.release.candidateVersion } else { $null }
  $rel = if ($p.release) {
    [ordered]@{
      releaseStatus              = $p.release.releaseStatus
      publicVersion              = $pubVer
      candidateVersion           = $canVer
      companionCandidateVersion  = if ($p.release.companionCandidateVersion) { $p.release.companionCandidateVersion } else { $null }
      companionPublicVersion     = if ($p.release.companionPublicVersion) { $p.release.companionPublicVersion } else { $null }
        publishedAt                = if ($p.release.publishedAt) { $p.release.publishedAt } else { $null }
        sourceCommit               = if ($p.release.sourceCommit) { $p.release.sourceCommit } else { $null }
        withdrawnVersion           = if ($p.release.withdrawnVersion) { $p.release.withdrawnVersion } else { $null }
        withdrawalReason           = if ($p.release.withdrawalReason) { $p.release.withdrawalReason } else { $null }
    }
  } else { $null }

  $artifactEntries = @()
  foreach ($a in @($p.artifacts)) {
    $artifactEntries += [ordered]@{
      filename      = $a.filename
      sizeBytes     = $a.sizeBytes
      sha256        = $a.sha256
      downloadUrl   = $a.downloadUrl
      sha256Url     = $a.sha256Url
      signingStatus = $a.signingStatus
      platform      = $a.platform
      distType      = $a.distType
    }
  }

  $verification = if ($p.verification) {
    [ordered]@{
      status               = $p.verification.status
      verifiedAt           = $p.verification.verifiedAt
      checkedAt            = if ($p.verification.checkedAt) { $p.verification.checkedAt } else { $null }
      verificationType     = if ($p.verification.verificationType) { @($p.verification.verificationType) } else { $null }
      downloadAvailability = if ($p.verification.downloadAvailability) { $p.verification.downloadAvailability } else { $null }
      receiptId            = $p.verification.receiptId
      receiptUrl           = $p.verification.receiptUrl
    }
  } else { $null }

  # Array fields must be bound from variables, not if/else expressions: an
  # if-branch emitting nothing assigns $null and serializes as null, not [].
  $platformsArr = @(); if ($p.platforms) { $platformsArr = @($p.platforms) }
  $testsArr = @(); if ($p.tests) { $testsArr = @($p.tests | ForEach-Object { [ordered]@{ label = $_.label; result = $_.result } }) }
  $evidenceArr = @(); if ($p.evidence) { $evidenceArr = @($p.evidence | ForEach-Object { if ($_ -is [string]) { [ordered]@{ label = ($_ -split '/')[-1]; url = $_ } } else { [ordered]@{ label = $_.label; url = $_.url } } }) }
  $proofLinksArr = @(); if ($p.proofLinks) { $proofLinksArr = @($p.proofLinks) }

  return [ordered]@{
    schemaVersion = 1
    id            = $p.id
    name          = $p.name
    state         = $p.state
    status        = $p.productStatus
    version       = $pubVer
    platforms     = $platformsArr
    packageId     = if ($p.packageId) { $p.packageId } else { $null }
    pageUrl       = "/$($p.id)/"
    truthUrl      = "/truth/products/$($p.id).json"
    release       = $rel
    download      = [ordered]@{
      available = -not [string]::IsNullOrWhiteSpace($p.downloadUrl)
      url       = if ($p.downloadUrl) { $p.downloadUrl } else { $null }
      sha256    = if ($p.sha256) { $p.sha256 } else { $null }
      sha256Url = if ($p.sha256Url) { $p.sha256Url } else { $null }
      label     = if ($p.downloadLabel) { $p.downloadLabel } else { $null }
    }
    artifacts     = $artifactEntries
    verification  = $verification
    tests         = $testsArr
    evidence      = $evidenceArr
    proofLinks    = $proofLinksArr
    source        = $source
  }
}

function Build-PublicTruth($source) {
  $indexEntries = @()
  $productDocs  = @()
  foreach ($p in $allProductState) {
    $pubVer = if ($p.release -and $p.release.publicVersion) { $p.release.publicVersion } else { $null }
    $indexEntries += [ordered]@{
      id       = $p.id
      name     = $p.name
      state    = $p.state
      status   = $p.productStatus
      version  = $pubVer
      pageUrl  = "/$($p.id)/"
      truthUrl = "/truth/products/$($p.id).json"
    }
    $productDocs += Build-PublicTruthProduct $p $source
  }
  $index = [ordered]@{
    schemaVersion = 1
    generatedFrom = 'site-manifest.json'
    schemaUrl     = '/truth/schema-v1.json'
    canonicalUrl  = $manifest.canonicalUrl
    source        = $source
    productCount  = $indexEntries.Count
    products      = $indexEntries
  }
  return [ordered]@{ index = $index; products = $productDocs }
}

# Human index cards for /truth/ — rendered from the same manifest model as the
# JSON so the page cannot disagree with the machine-readable surface.
function Build-TruthIndexCards {
  $cards = ''
  foreach ($p in $allProductState) {
    $statusLabel = if ($manifest.statusTaxonomy -and $manifest.statusTaxonomy.PSObject.Properties[$p.productStatus]) { $manifest.statusTaxonomy.($p.productStatus) } else { $p.productStatus }
    $ver = if ($p.release -and $p.release.publicVersion) { "v$($p.release.publicVersion)" } elseif ($p.release -and $p.release.withdrawnVersion) { "Withdrawn v$($p.release.withdrawnVersion)" } else { 'Unreleased' }
    $artCount = @($p.artifacts).Count
    $artWord = if ($artCount -eq 1) { 'artifact' } else { 'artifacts' }
    # "Public" artifacts only exist when the release is actually public. HOLD /
    # proof / candidate states record artifacts without publishing them.
    $isPublic = $p.release -and ($p.release.releaseStatus -in @('PUBLIC_RELEASE','FROZEN'))
    $artScope = if ($isPublic) { 'public' } else { 'recorded' }
    $cards += @"
        <article class="detail-card">
          <h3>$(Html-Attr $p.name)</h3>
          <p>$(Html-Attr $statusLabel) · $(Html-Attr $ver) · $artCount $artScope $artWord</p>
          <p><a class="text-link" href="/truth/products/$(Html-Attr $p.id).json">View JSON ↗</a> · <a class="text-link" href="/$(Html-Attr $p.id)/">Product page ↗</a></p>
        </article>
"@
  }
  return $cards
}

# ─────────────────────────────────────────────────────────────────────────────
# PF-TF1 — The Truth Files: human-readable layer over /truth/*.json.
# Every fact is derived field-by-field from the same manifest model that emits
# the machine records, so the two surfaces can never disagree.
# ─────────────────────────────────────────────────────────────────────────────
function Build-TruthFileCards {
  # CP-0185 P1: status first. Cards are grouped by productStatus in first-seen
  # order, each group labelled with its taxonomy label and count, with a jump
  # row above. Card markup and facts are unchanged.
  $groups = [ordered]@{}
  foreach ($p in $allProductState) {
    $statusLabel = if ($manifest.statusTaxonomy -and $manifest.statusTaxonomy.PSObject.Properties[$p.productStatus]) { $manifest.statusTaxonomy.($p.productStatus) } else { $p.productStatus }
    $gKey = ([string]$p.productStatus).ToLower() -replace '[^a-z0-9]+', '-'
    if (-not $groups.Contains($gKey)) { $groups[$gKey] = [ordered]@{ label = [string]$statusLabel; cards = @() } }
    $groups[$gKey].cards += (Build-TruthFileCard $p)
  }
  $jump = ($groups.Keys | ForEach-Object { "<a href=`"#tf-group-$_`">$(Html-Attr $groups[$_].label) <b>$(@($groups[$_].cards).Count)</b><span class=`"sr-only`"> $(if (@($groups[$_].cards).Count -eq 1) { 'record' } else { 'records' })</span></a>" }) -join ''
  $out = "<nav class=`"tf-status-jump`" aria-label=`"Records by status`">$jump</nav>"
  foreach ($k in $groups.Keys) {
    $n = @($groups[$k].cards).Count
    $out += @"

      <section class="tf-group" id="tf-group-$k" aria-labelledby="tf-group-$k-title">
        <h3 class="tf-group-title" id="tf-group-$k-title">$(Html-Attr $groups[$k].label) <span class="tf-group-count">$n $(if ($n -eq 1) { 'record' } else { 'records' })</span></h3>
        <div class="tf-grid">$($groups[$k].cards -join '')
        </div>
      </section>
"@
  }
  return $out
}

function Build-TruthFileCard($p) {
  $cards = ''
  foreach ($p in @($p)) {
    $stateLabel = if ($manifest.stateLabels -and $manifest.stateLabels.PSObject.Properties[$p.state]) { $manifest.stateLabels.($p.state) } else { $p.state }
    $statusLabel = if ($manifest.statusTaxonomy -and $manifest.statusTaxonomy.PSObject.Properties[$p.productStatus]) { $manifest.statusTaxonomy.($p.productStatus) } else { $p.productStatus }
    $ver = if ($p.release -and $p.release.publicVersion) { "v$($p.release.publicVersion)" } elseif ($p.release -and $p.release.withdrawnVersion) { "Withdrawn v$($p.release.withdrawnVersion)" } else { 'Unreleased' }
    $plats = if ($p.platforms) { ($p.platforms -join ' · ') } else { $p.platform }
    $cardText = if (-not [string]::IsNullOrWhiteSpace([string]$p.statusStatement)) { [string]$p.statusStatement } else { [string]$p.cardSummary }
    $cards += @"
        <a class="tf-card" href="/truth-files/$(Html-Attr $p.id)/">
          <div class="tf-card-head">$($p.markSvg)<div><h4>$(Html-Attr $p.name)</h4><span class="tf-card-state">$(Html-Attr $stateLabel)</span></div></div>
          <p>$(Html-Attr $cardText)</p>
          <div class="tf-card-facts"><span><b>$(Html-Attr $ver)</b> · $(Html-Attr $statusLabel)</span><span>$(Html-Attr $plats)</span></div>
          <span class="tf-open">Open the record →</span>
        </a>
"@
  }
  return $cards
}

# A-13: one dated website note per annotated custody limit, rendered inside
# that limit's own list item after its verbatim text. '' when none.
function Get-LimitNoteHtml($productId, [int]$limitIndex) {
  $lnMatch = @(@($manifest.limitNotes) | Where-Object { $_ -and [string]$_.productId -ceq [string]$productId -and [int]$_.limitIndex -eq $limitIndex }) | Select-Object -First 1
  if (-not $lnMatch) { return '' }
  return '<br><span class="limit-note"><strong>Website note (as of ' + (Html-Attr ([string]$lnMatch.asOf)) + ').</strong> ' + (Html-Attr ([string]$lnMatch.note)) + '</span>'
}

function Build-TruthFileShell($module, $source) {
  # Full-document renderer for /truth-files/<id>/ — the human face of
  # /truth/products/<id>.json. Same facts, same build pass.
  $p = $productStateSource.Get($module.id)
  $name = Html-Attr $p.name
  $stateLabel = if ($manifest.stateLabels -and $manifest.stateLabels.PSObject.Properties[$p.state]) { $manifest.stateLabels.($p.state) } else { $p.state }
  $statusLabel = if ($manifest.statusTaxonomy -and $manifest.statusTaxonomy.PSObject.Properties[$p.productStatus]) { $manifest.statusTaxonomy.($p.productStatus) } else { $p.productStatus }
  $statusClass = ($p.productStatus).ToLowerInvariant()

  # ── CURRENT TRUTH ──────────────────────────────────────────────────────────
  $ver = if ($p.release -and $p.release.publicVersion) { "v$($p.release.publicVersion)" } elseif ($p.release -and $p.release.withdrawnVersion) { "Withdrawn v$($p.release.withdrawnVersion)" } else { 'Unreleased' }
  $relStatus = if ($p.release -and $p.release.releaseStatus) { $p.release.releaseStatus } else { 'UNRELEASED' }
  $relLabel = if ($manifest.statusTaxonomy -and $manifest.statusTaxonomy.PSObject.Properties[$relStatus]) { $manifest.statusTaxonomy.($relStatus) } else { $relStatus }
  $plats = if ($p.platforms) { ($p.platforms -join ', ') } else { $p.platform }
  $artCount = @($p.artifacts).Count
  # Artifacts are only "public" when the release is public. HOLD/proof/candidate
  # records keep artifacts on file without publishing them — recorded, not public.
  $isPublicRelease = $p.release -and ($p.release.releaseStatus -in @('PUBLIC_RELEASE','FROZEN'))
  $artScope = if ($isPublicRelease) { 'public' } else { 'recorded' }
  $artLine = if ($artCount -gt 0) { "$artCount $artScope artifact$(if($artCount -ne 1){'s'})" } else { 'No public artifact' }
  $withheld = @(Get-UnofferedArtifactIndexes $p)
  if ($artCount -gt 0 -and $withheld.Count -gt 0) {
    $dot = [char]0x00B7
    $offeredCount = @(0..($artCount - 1) | Where-Object { $withheld -notcontains $_ -and @($p.artifacts)[$_].downloadUrl }).Count
    $moreCount = $artCount - $offeredCount
    $artLine += " $dot $offeredCount file$(if ($offeredCount -ne 1) { 's' }) offered here $dot $moreCount more recorded in the release record"
  }
  $downloadLine = if ($p.downloadUrl) { 'Artifact available for download' } else { 'Not publicly downloadable' }
  $candBits = @()
  if ($p.release -and $p.release.candidateVersion) { if (-not [string]::IsNullOrWhiteSpace([string]$p.candidateStatus)) { $candBits += (Html-Attr $p.candidateStatus) } else { $candBits += "Candidate v$(Html-Attr $p.release.candidateVersion) in evaluation" } }
  if ($p.release -and $p.release.companionCandidateVersion) { $candBits += "Companion candidate v$(Html-Attr $p.release.companionCandidateVersion)" }
  $candLine = if ($candBits.Count -gt 0) { '<span class="tf-sub">' + ($candBits -join ' · ') + '</span>' } else { '' }
  $compLine = if ($p.release -and $p.release.companionPublicVersion) { "<span class=`"tf-sub`">Companion v$(Html-Attr $p.release.companionPublicVersion)$(if (Test-CompanionDownloadOffered $p) { '' } else { ' ' + [char]0x00B7 + ' not offered here' })</span>" } else { '' }
  $pkgLine = if ($p.packageId) { "<span class=`"tf-sub`">$(Html-Attr $p.packageId)</span>" } else { '' }
  $pkgFact = if ($pkgLine) { '<div class="tf-fact"><dt>Package</dt><dd>' + $pkgLine + '</dd></div>' } else { '' }
  # A withdrawn record states its recorded reason; no withdrawal date exists in the record or the v2 schema.
  $withdrawalFact = ''
  if ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN') {
    $withdrawalReasonHtml = if (-not [string]::IsNullOrWhiteSpace([string]$p.release.withdrawalReason)) { Html-Attr $p.release.withdrawalReason } else { 'Reason not recorded' }
    $withdrawalFact = '<div class="tf-fact"><dt>Withdrawal</dt><dd>' + $withdrawalReasonHtml + '<span class="tf-sub">Withdrawal date: not recorded</span></dd></div>'
  }

  # ── VERIFIED AGAINST ───────────────────────────────────────────────────────
  $vRows = @()
  $verif = $p.verification
  if ($verif -and $verif.status) {
    # K5 rule 7: the chip is the first-party release report, in words; the raw
    # record status stays machine-readable in data-report-status.
    $tfWithdrawn = $p.release -and $p.release.releaseStatus -eq 'WITHDRAWN'
    $chipText = if ($tfWithdrawn) { StateWord 'releaseReportWithdrawn' } elseif ($verif.status -eq 'VERIFIED') { StateWord 'releaseReportPassing' } else { [string]$verif.status }
    $vClass = if ($verif.status -eq 'VERIFIED' -and -not $tfWithdrawn) { 'verified' } else { 'pending' }
    $when = if ($verif.verifiedAt) { "$(Html-Attr (StateWord 'releaseReportStamp')) $(Html-Attr $verif.verifiedAt)" } elseif ($verif.checkedAt) { "Checked $(Html-Attr $verif.checkedAt)" } else { '' }
    $whenNote = if ($when) { '<span class="tf-v-note">' + $when + '</span>' } else { '' }
    $vRows += "<li><span class=`"tf-v-label`">$(Html-Attr (StateWord 'releaseReportChip'))</span><span class=`"tf-v-val`"><span class=`"tf-chip $vClass`" data-report-status=`"$(Html-Attr $verif.status)`">$(Html-Attr $chipText)</span></span>$whenNote</li>"
  }
  if ($p.release -and $p.release.publishedAt) {
    $vRows += "<li><span class=`"tf-v-label`">Publication state</span><span class=`"tf-v-val`">$(Html-Attr $relLabel)</span><span class=`"tf-v-note`">Published $(Html-Attr $p.release.publishedAt)</span></li>"
  } else {
    $vRows += "<li><span class=`"tf-v-label`">Publication state</span><span class=`"tf-v-val`">$(Html-Attr $relLabel)</span></li>"
  }
  if ($p.release -and $p.release.sourceCommit) {
    $vRows += "<li><span class=`"tf-v-label`">Source identity</span><span class=`"tf-v-val`"><code class=`"inline`">$(Html-Attr ($p.release.sourceCommit.Substring(0,12)))</code></span><span class=`"tf-v-note`">Release source commit</span></li>"
  }
  $artIndex = 0
  foreach ($a in @($p.artifacts)) {
    $sign = if ($a.signingStatus -eq 'PRODUCTION_SIGNED') { if ($p.id -eq 'forgecast') { 'Signed' } else { 'Production-signed' } } elseif ($a.signingStatus -eq 'DEBUG_SIGNED') { 'Debug-signed' } else { 'Unsigned' }
    # Full 64-hex digest, wrapped (forged-continuity R1: record room shows complete, copyable hashes; the 16-char prefix remains a substring so test-truth-files.ps1:62 still matches)
    $artNote = 'SHA-256 <code class="inline tf-sha">' + (Html-Attr $a.sha256) + '</code> · ' + (Html-Attr $sign)
    if ($a.distType) { $artNote += ' · ' + (Html-Attr $a.distType) }
    if (-not $a.downloadUrl) { $artNote += ' · not public' }
    if ($withheld.Count -gt 0) { $artNote += $(if ($a.downloadUrl -and $withheld -notcontains $artIndex) { ' · Offered here: yes' } else { ' · Offered here: no' }) }
    $vRows += "<li><span class=`"tf-v-label`">$artScope artifact</span><span class=`"tf-v-val`">$(Html-Attr $a.filename)</span><span class=`"tf-v-note`">$artNote</span></li>"
    $artIndex++
  }
  if ($p.tests -and @($p.tests).Count -gt 0) {
    $testBits = (@($p.tests) | ForEach-Object { "$(Html-Attr $_.label) $(Html-Attr $_.result)" }) -join ' · '
    $vRows += "<li><span class=`"tf-v-label`">Test gates</span><span class=`"tf-v-val`">$testBits</span></li>"
  }

  # ── KNOWN LIMITS ───────────────────────────────────────────────────────────
  $limitsBlock = ''
  if ($p.limits -and @($p.limits).Count -gt 0) {
    $limitList = @($p.limits)
    $limitItems = for ($limitIdx = 0; $limitIdx -lt $limitList.Count; $limitIdx++) { "<li>$(Html-Attr $limitList[$limitIdx])$(Get-LimitNoteHtml $p.id $limitIdx)</li>" }
    $items = @($limitItems) -join "`n"
    $limitsBlock = "<ul class=`"tf-limit-list`">`n$items`n</ul>"
  } else {
    $limitsBlock = '<ul class="tf-limit-list"><li>No product-specific limits are recorded in the release record.</li></ul>'
  }

  # ── RECORD ─────────────────────────────────────────────────────────────────
  $rRows = @()
  if ($p.release -and $p.release.publishedAt) { $rRows += "<li><span class=`"tf-rec-label`">Released</span><span>$(Html-Attr $p.release.publishedAt)</span></li>" }
  if ($p.lastVerified) { $rRows += "<li><span class=`"tf-rec-label`">$(Html-Attr (StateWord 'releaseReportDate'))</span><span>$(Html-Attr $p.lastVerified)</span></li>" }
  if ($verif -and $verif.receiptUrl) { $rRows += "<li><span class=`"tf-rec-label`">Verification</span><a href=`"$(Html-Attr $verif.receiptUrl)`">Receipt ↗</a></li>" }
  foreach ($e in @($p.evidence)) {
    $eUrl = if ($e -is [string]) { $e } else { $e.url }
    $eLabel = if ($e -is [string]) { ($e -split '/')[-1] } else { $e.label }
    $eLabelHtml = Html-Attr $eLabel
    if ([string]::IsNullOrWhiteSpace([string]$eUrl)) {
      $rRows += '<li><span class="tf-rec-label">Evidence</span><span>' + $eLabelHtml + '</span></li>'
    } else {
      $eUrlHtml = Html-Attr $eUrl
      $rRows += '<li><span class="tf-rec-label">Evidence</span><a href="' + $eUrlHtml + '">' + $eLabelHtml + ' ↗</a></li>'
    }
  }
  # Evidence the authored source records without a public URL stays visible as text.
  foreach ($u in @($p.unlinkedEvidence)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$u)) { $rRows += '<li><span class="tf-rec-label">Evidence</span><span>' + (Html-Attr $u) + '</span></li>' }
  }
  foreach ($pl in @($p.proofLinks)) {
    $rRows += "<li><span class=`"tf-rec-label`">Proof</span><a href=`"$(Html-Attr $pl)`">$(Html-Attr (($pl -split '/')[-1])) ↗</a></li>"
  }
  $rRows += "<li><span class=`"tf-rec-label`">Ledger</span><a href=`"/proof/`">Release records ↗</a></li>"

  # Freshness line — truth binds to the committed source tree, not wall clock.
  $srcLine = if ($source -and $source.commit) { "Generated from source commit <code class=`"inline`">$(Html-Attr $source.commit.Substring(0,12))</code> ($(Html-Attr ($source.committedAt -replace 'T.*',''))) — the same commit this site's public truth is bound to." } else { '' }
  $freshLine = if ($srcLine) { '<p class="tf-fresh" style="margin-top:18px;color:var(--muted);font-size:.82rem">' + $srcLine + '</p>' } else { '' }

  # A-07: name only records that are published. Shared-truth builds also write
  # /truth/v2/ (scripts/build-truth-v2.cjs); fixture builds do not, so they name
  # and link the v1 record only.
  $tfId = Html-Attr $p.id
  if ($script:sharedReleaseTruth) {
    $machineText = "This page is the human-readable view of this product's published machine records. The canonical record is the v2 record; the v1 record is a derived compatibility view. Both are built from <code class=`"inline`">release-truth.json</code>, an authored build input kept in source custody and not published. Same facts, same build, deterministic bytes."
    $machineV2Link = "`n        <a class=`"button button-secondary`" href=`"/truth/v2/products/$tfId.json`">View canonical v2 JSON →</a>"
  } else {
    $machineText = "This page is the human-readable view of this product's machine record. Same facts, same build, deterministic bytes."
    $machineV2Link = ''
  }
  $metaDesc = Html-Attr ("Truth File: current public record for " + $p.name + " — release " + $ver + ", verification state, known limits, and published proof.")
  $summary = Html-Attr $p.summary
  $shell = @"
<!doctype html>
<!-- @page truth-files-$($p.id) -->
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta content="width=device-width, initial-scale=1.0" name="viewport"/>
<title>Truth File — $name | The Proof Foundry</title>
<meta content="$metaDesc" name="description"/>
<meta content="index, follow" name="robots"/>
<meta content="#0B0F14" name="theme-color"/>
<link href="https://theprooffoundry.com/truth-files/$($p.id)/" rel="canonical"/>
<link href="/truth/products/$($p.id).json" rel="alternate" title="Machine record" type="application/json"/>
<link href="/brand/PF_HEADER_MARK.svg" rel="icon" type="image/svg+xml"/>
<meta content="Truth File — $name" property="og:title"/>
<meta content="$metaDesc" property="og:description"/>
<meta content="website" property="og:type"/>
<meta content="https://theprooffoundry.com/truth-files/$($p.id)/" property="og:url"/>
<meta content="The Proof Foundry" property="og:site_name"/>
<meta content="https://theprooffoundry.com/brand/PF_SOCIAL_CARD.png" property="og:image"/>
<meta content="summary_large_image" name="twitter:card"/>
<meta content="https://theprooffoundry.com/brand/PF_SOCIAL_CARD.png" name="twitter:image"/>
<link href="/styles.css" rel="stylesheet"/>
<link href="/studio.css" rel="stylesheet"/>
<link href="/truth-files.css" rel="stylesheet"/>
</head>
<body class="studio secondary-page product-page tf-page product-$($p.id)">
<!-- @include header -->
<main id="main-content">
  <div class="store-shell">
    <nav class="tf-breadcrumb" aria-label="Breadcrumb"><a href="/truth-files/">The Truth Files</a><span aria-hidden="true">/</span><span>$name</span></nav>

    <section class="tf-hero" aria-labelledby="tf-product-title">
      <p class="tf-hero-kicker">Product record</p>
      <div class="tf-product-head">$($p.markSvg)<div><h1 id="tf-product-title">$name</h1><span class="tf-state">$(Html-Attr $(if ($stateLabel -eq $statusLabel) { $stateLabel } else { "$stateLabel · $statusLabel" }))</span></div></div>
      <p class="tf-product-summary">$summary</p>
    </section>

    <section class="tf-section" aria-labelledby="tf-current">
      <h2 id="tf-current">Current truth</h2>
      <dl class="tf-facts">
        <div class="tf-fact"><dt>Version</dt><dd>$(Html-Attr $ver)$compLine$candLine</dd></div>
        <div class="tf-fact"><dt>Platform</dt><dd>$(Html-Attr $plats)</dd></div>
        <div class="tf-fact"><dt>Release state</dt><dd>$(Html-Attr $relLabel)</dd></div>
        $withdrawalFact
        <div class="tf-fact"><dt>Artifact</dt><dd>$downloadLine<span class="tf-sub">$(Html-Attr $artLine)</span></dd></div>
        $pkgFact
      </dl>
    </section>

    <section class="tf-section" aria-labelledby="tf-verified">
      <h2 id="tf-verified">Verified against</h2>
      <ul class="tf-verify-list">
$($vRows -join "`n")
      </ul>
    </section>

    <section class="tf-section" aria-labelledby="tf-limits">
      <h2 id="tf-limits">Known limits</h2>
$limitsBlock
    </section>

    <section class="tf-section" aria-labelledby="tf-record">
      <h2 id="tf-record">Record</h2>
      <ul class="tf-record-list">
$($rRows -join "`n")
        <li><span class="tf-rec-label">Product page</span><a href="$(Html-Attr $p.route)">$name ↗</a></li>
      </ul>
      $freshLine
    </section>

    <section class="tf-section" aria-labelledby="tf-machine">
      <h2 id="tf-machine">Machine record</h2>
      <div class="tf-machine">
        <p>$machineText</p>
        <a class="button button-secondary" href="/truth/products/$(Html-Attr $p.id).json">View v1 JSON →</a>$machineV2Link
      </div>
    </section>
  </div>
</main>
<!-- @include footer -->
<script src="/site.js" defer></script>
</body></html>
"@
  return $shell
}

function Build-LatestVerification {
  # Return a generated "latest site verification" summary based on the most recent
  # verification.verifiedAt or release.publishedAt across all visible products.
  # Returns null properties when no evidence exists so the template cannot
  # fabricate a "Latest" claim.
  $latestDate = $null
  $latestProduct = $null
  $latestEvent = $null
  foreach ($p in $allProductState) {
    $candidates = @()
    if ($p.verification -and $p.verification.verifiedAt) { $candidates += @{ Date = $p.verification.verifiedAt; Product = $p; Event = 'artifact verified' } }
    if ($p.release -and $p.release.publishedAt) { $candidates += @{ Date = $p.release.publishedAt; Product = $p; Event = 'public release' } }
    if ($p.lastVerified -and (-not $p.verification -or -not $p.verification.verifiedAt)) { $candidates += @{ Date = $p.lastVerified; Product = $p; Event = 'last verified' } }
    foreach ($c in $candidates) {
      if (-not $latestDate -or $c.Date -gt $latestDate) {
        $latestDate = $c.Date
        $latestProduct = $c.Product
        $latestEvent = $c.Event
      }
    }
  }
  return @{
    date    = $latestDate
    product = if ($latestProduct) { $latestProduct.displayName } else { $null }
    event   = $latestEvent
  }
}

function Get-VerificationStatus($dimension, $p) {
  # Returns (label, value, cssClass) for a verification dimension
  $label = if ($manifest.verificationLabels.$dimension) { $manifest.verificationLabels.$dimension } else { $dimension }
  $hasType = $p.verification -and $p.verification.verificationType -and ($p.verification.verificationType -contains $dimension)

  $value = ''
  $cssClass = ''

  switch ($dimension) {
    'ARTIFACT_HASH_PUBLISHED' {
      $hasHash = ($p.artifacts -and ($p.artifacts | Where-Object { $_.sha256 }).Count -gt 0) -or $p.sha256
      $value = if ($hasHash) { 'PUBLISHED' } else { 'NOT_PUBLISHED' }
      $cssClass = if ($hasHash) { 'published' } else { 'not-published' }
    }
    'ARTIFACT_HASH_VERIFIED' {
      $hasHash = ($p.artifacts -and ($p.artifacts | Where-Object { $_.sha256 }).Count -gt 0) -or $p.sha256
      $verified = $hasHash -and ($p.verification.status -eq 'VERIFIED')
      $value = if ($verified) { 'VERIFIED' } else { 'PENDING' }
      $cssClass = if ($verified) { 'verified' } else { 'pending' }
    }
    'ARTIFACT_CUSTODY' {
      $value = if ($hasType) { $evidenceClassStates[(Get-EvidenceClass $dimension $p)] } else { 'PENDING' }
      $cssClass = EvidenceStateCss $value
    }
    'RUNTIME_VALIDATION' {
      $value = if ($hasType) { $evidenceClassStates[(Get-EvidenceClass $dimension $p)] } else { 'PENDING' }
      $cssClass = EvidenceStateCss $value
    }
    'REALITY_GATE' {
      $value = if ($hasType) { $evidenceClassStates[(Get-EvidenceClass $dimension $p)] } else { 'PENDING' }
      $cssClass = EvidenceStateCss $value
    }
    'PUBLIC_DOWNLOAD' {
      if ($p.presentation -and $p.presentation.downloadUnavailable) {
        $value = 'UNAVAILABLE'
        $cssClass = 'not-published'
      } else {
        $hasDownload = ($p.artifacts -and ($p.artifacts | Where-Object { $_.downloadUrl }).Count -gt 0) -or $p.downloadUrl
        $value = if ($hasDownload) { 'PUBLISHED' } else { 'NOT_PUBLISHED' }
        $cssClass = if ($hasDownload) { 'published' } else { 'not-published' }
      }
    }
    'CODE_SIGNING' {
      $signing = if ($p.artifacts -and $p.artifacts.Count -gt 0) { $p.artifacts[0].signingStatus } else { 'UNSIGNED' }
      if (-not $signing) { $signing = 'UNSIGNED' }
      $statusMap = @{ 'PRODUCTION_SIGNED' = 'SIGNED'; 'DEBUG_SIGNED' = 'DEBUG SIGNED'; 'UNSIGNED' = 'UNSIGNED' }
      $value = if ($statusMap.ContainsKey($signing)) { $statusMap[$signing] } else { $signing }
      $cssClass = if ($signing -eq 'PRODUCTION_SIGNED') { 'verified' } elseif ($signing -eq 'DEBUG_SIGNED') { 'pending' } else { 'not-published' }
    }
    'RELEASE_AUTHORIZATION' {
      if ($p.release -and $p.release.releaseStatus -eq 'HOLD') { $value = 'HOLD'; $cssClass = 'pending' }
      elseif ($p.release -and ($p.release.releaseStatus -in @('PUBLIC_RELEASE','FROZEN'))) { $value = 'AUTHORIZED'; $cssClass = 'verified' }
      else { $value = 'PENDING'; $cssClass = 'pending' }
    }
    'PUBLICATION_STATUS' {
      $value = $p.release.releaseStatus
      $cssClass = if ($p.release.releaseStatus -in @('PUBLIC_RELEASE','FROZEN')) { 'verified' } elseif ($p.release.releaseStatus -eq 'HOLD') { 'pending' } else { 'not-published' }
    }
    default { $value = 'PENDING'; $cssClass = 'pending' }
  }

  return @($label, $value, $cssClass)
}

function Get-EvidenceClass($dimension, $p) {
  $ec = if ($p.presentation) { $p.presentation.evidenceClass } else { $null }
  $c = if ($ec -and $ec.PSObject.Properties[$dimension]) { [string]$ec.$dimension } else { 'NONE' }
  if (-not $evidenceClassStates.ContainsKey($c)) { return 'NONE' }
  return $c
}
function Get-EvidenceClassMap($p) {
  $map = [ordered]@{}
  foreach ($d in $evidenceGatedDimensions) { $map[$d] = Get-EvidenceClass $d $p }
  return $map
}
function EvidenceStateCss($value) {
  if ($value -eq 'VERIFIED') { return 'verified' }
  if ($value -eq 'NOT_PUBLISHED') { return 'not-published' }
  return 'pending'
}
# The evidence a gated cell rests on, as a sibling <dd> (the status <dd> must
# stay text-only: home-receipt-truth.check.mjs parses it for parity).
function Get-EvidenceNote($dimension, $p) {
  $listed = $p.verification -and $p.verification.verificationType -and ($p.verification.verificationType -contains $dimension)
  $class = if ($listed) { Get-EvidenceClass $dimension $p } else { 'NONE' }
  $text = [string]$manifest.labels.evidenceNotes.$class
  $url = if ($class -notin @('NONE','ID_ONLY') -and $p.verification) { [string]$p.verification.receiptUrl } else { '' }
  if ($url -like 'https://*') { return "<dd class=`"matrix-evidence`"><a href=`"$(Html-Attr $url)`" target=`"_blank`" rel=`"noopener`">$(Html-Attr $text)</a></dd>" }
  return "<dd class=`"matrix-evidence`">$(Html-Attr $text)</dd>"
}
# One code-signing row, or one per (platform, status) when artifacts differ.
function Get-CodeSigningRows($p) {
  $arts = @($p.artifacts | Where-Object { $_ })
  $sig = @($arts | ForEach-Object { if ($_.signingStatus) { [string]$_.signingStatus } else { 'UNSIGNED' } })
  if ($arts.Count -lt 2 -or @($sig | Select-Object -Unique).Count -lt 2) {
    $r = Get-VerificationStatus 'CODE_SIGNING' $p
    return @([pscustomobject]@{ Label = $r[0]; Value = $r[1]; Css = $r[2] })
  }
  $label = if ($manifest.verificationLabels.CODE_SIGNING) { $manifest.verificationLabels.CODE_SIGNING } else { 'CODE_SIGNING' }
  $statusMap = @{ 'PRODUCTION_SIGNED' = 'SIGNED'; 'DEBUG_SIGNED' = 'DEBUG SIGNED'; 'UNSIGNED' = 'UNSIGNED' }
  $rows = @(); $seen = @{}
  for ($i = 0; $i -lt $arts.Count; $i++) {
    $s = $sig[$i]
    $plat = if ($arts[$i].platform) { [string]$arts[$i].platform } else { [string]$arts[$i].filename }
    $key = "$plat|$s"
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    $value = if ($statusMap.ContainsKey($s)) { $statusMap[$s] } else { $s }
    $css = if ($s -eq 'PRODUCTION_SIGNED') { 'verified' } elseif ($s -eq 'DEBUG_SIGNED') { 'pending' } else { 'not-published' }
    $rows += [pscustomobject]@{ Label = "$label ($plat)"; Value = $value; Css = $css }
  }
  return $rows
}
# The /proof/ date stamp names a check only when that check reads VERIFIED.
function Get-VerificationStamp($p) {
  if ((Get-VerificationStatus 'REALITY_GATE' $p)[1] -eq 'VERIFIED') { return "$($manifest.verificationLabels.REALITY_GATE) verified" }
  if ((Get-VerificationStatus 'ARTIFACT_CUSTODY' $p)[1] -eq 'VERIFIED') { return (StateWord 'artifactVerifiedStamp') }
  return (StateWord 'releaseReportStamp')
}

function Build-ReceiptCards {
  $cards = @()
  foreach ($p in $allProductState) {
    $t = ProductTokens $p

    # status text and CSS class from canonical productStatus
    $ps = if ($p.productStatus) { $manifest.statusTaxonomy.$($p.productStatus) } else { if ($p.proofStatus) { $p.proofStatus } else { 'verification pending' } }
    $statusClass = if ($p.productStatus) { $p.productStatus.ToLower() } else { ($p.state -replace ' ', '-') }

    # route link
    if ($p.route -like 'http*') {
      $routeLink = "<a href=`"$(Html-Attr $p.route)`" target=`"_blank`" rel=`"noopener`">External link</a>"
    } elseif ($p.route -like '/*') {
      $routeLink = "<a href=`"$(Html-Attr $p.route)`">$(Html-Attr $p.route)</a>"
    } else {
      $routeLink = '<span style="color:var(--muted);">N/A</span>'
    }

    # public version / candidate version
    $publicVer = if ($p.release -and $p.release.publicVersion) { $p.release.publicVersion } else { $p.version }
    $candidateVer = if ($p.release -and $p.release.candidateVersion) { $p.release.candidateVersion } else { '' }
    if ($publicVer) {
      $verHtml = "<dd>v$(Html-Attr $publicVer)</dd>"
      if ($candidateVer -and $candidateVer -ne $publicVer) {
        $candidateStatus = if (-not [string]::IsNullOrWhiteSpace([string]$p.candidateStatus)) { [string]$p.candidateStatus } elseif ($p.presentation -and -not [string]::IsNullOrWhiteSpace([string]$p.presentation.candidateStatus)) { [string]$p.presentation.candidateStatus } else { "$(StateWord 'candidatePill') v$candidateVer" }
        $verHtml += "<dd class='candidate-version'>$(Html-Attr $candidateStatus)</dd>"
      }
    } elseif ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN' -and $p.release.withdrawnVersion) {
      $verHtml = "<dd>$(Html-Attr (StateWord 'withdrawnVersionCell')) (v$(Html-Attr $p.release.withdrawnVersion))</dd>"
    } else {
      $verHtml = '<dd style="color:var(--muted);">Unreleased</dd>'
    }
    # CP-0185 P1: one index row per receipt, from the same values as its card.
    $idxVer = if ($publicVer) { "v$publicVer" + $(if ($p.release -and $p.release.companionPublicVersion -and [string]$p.release.companionPublicVersion -ne [string]$publicVer) { " $([char]0x00B7) companion v$($p.release.companionPublicVersion)" } else { '' }) } elseif ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN' -and $p.release.withdrawnVersion) { "$(StateWord 'withdrawnVersionCell') (v$($p.release.withdrawnVersion))" } else { 'Unreleased' }
    $script:ReceiptIndexRows += "<li><a href=`"#receipt-$(Html-Attr $p.id)`"><b>$(Html-Attr $t['name'])</b><span class=`"ri-platform`">$(Html-Attr $t['platform'])</span><span class=`"ri-version`">$(Html-Attr $idxVer)</span><span class=`"ri-state ri-state--$(Html-Attr $statusClass)`">$(Html-Attr $ps)</span></a></li>"

    # primary artifact + full SHA-256
    $primaryArtifact = $null
    if ($p.artifacts) { foreach ($a in $p.artifacts) { if (-not [string]::IsNullOrWhiteSpace($a.sha256)) { $primaryArtifact = $a; break } } }
    if (-not $primaryArtifact -and $p.sha256) { $primaryArtifact = @{ filename = if ($t['artifactFilename']) { $t['artifactFilename'] } else { '' }; sha256 = $p.sha256; downloadUrl = $p.downloadUrl; sha256Url = $p.sha256Url } }

    if ($primaryArtifact -and $primaryArtifact.sha256) {
      $fn = if ($primaryArtifact.filename) { Html-Attr $primaryArtifact.filename } else { 'Artifact' }
      # Name the build this checksum covers. The card's "Public version" row sits a
      # few lines above, so an unattributed hash reads as the public release's
      # checksum. If artifact and public versions differ, identify the artifact's
      # scope to avoid implying that the checksum verifies another build.
      $artifactVersions = @([regex]::Matches("$($primaryArtifact.filename) $($primaryArtifact.downloadUrl)", '(?<![\d.])(\d+\.\d+\.\d+(?:-[a-zA-Z0-9._]+)?)(?![\d.])') |
                            ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
      $scopeNote = ''
      if ($publicVer -and $artifactVersions.Count -gt 0 -and ($artifactVersions -notcontains $publicVer)) {
        $scopeLabel = if ($candidateVer -and ($artifactVersions -contains $candidateVer)) { "candidate v$candidateVer" } else { "v$($artifactVersions[0])" }
        $scopeNote = " <span class=`"sha256-scope`">$(Html-Attr $scopeLabel) &mdash; not the public v$(Html-Attr $publicVer)</span>"
      }
      $shaEsc = Html-Attr $primaryArtifact.sha256
      $shaBlock = @"
        <p class="sha256-file">Checksum covers <span class="sha256-filename">$fn</span>$scopeNote</p>
        <div class="sha256-block" data-sha256="$shaEsc">
          <code class="sha256-value">$shaEsc</code>
          <button type="button" class="sha256-copy" aria-label="Copy SHA-256 for $fn" title="Copy SHA-256">Copy</button>
        </div>
        <p class="sha256-prefix-note">SHA-256 prefix: <span class="code" title="$shaEsc">$(Html-Attr $primaryArtifact.sha256.Substring(0,16))&hellip;</span></p>
"@
    } else {
      $shaBlock = '<p style="color:var(--muted);">No public artifact hash.</p>'
    }

    # typed verification matrix (K5: evidence-gated, no release-authority row;
    # a withdrawn product gets one historical line instead)
    if ($p.release -and $p.release.releaseStatus -eq 'WITHDRAWN') {
      $wv = if ($p.release.withdrawnVersion) { ' v' + (Html-Attr $p.release.withdrawnVersion) } else { '' }
      $matrix = "<p class='verification-withdrawn'>$(Html-Attr (StateWord 'withdrawnVersionCell'))$wv $([char]0x2014) $(Html-Attr (StateWord 'withdrawnChecks'))</p>"
    } else {
      $matrixDims = @('ARTIFACT_HASH_PUBLISHED','ARTIFACT_HASH_VERIFIED','ARTIFACT_CUSTODY','RUNTIME_VALIDATION','REALITY_GATE','PUBLIC_DOWNLOAD','CODE_SIGNING','PUBLICATION_STATUS')
      $matrixRows = @()
      foreach ($dim in $matrixDims) {
        if ($dim -eq 'CODE_SIGNING') {
          foreach ($row in @(Get-CodeSigningRows $p)) { $matrixRows += "<div><dt>$(Html-Attr $row.Label)</dt><dd class=`"status-$($row.Css)`">$(Html-Attr $row.Value)</dd></div>" }
          continue
        }
        $r = Get-VerificationStatus $dim $p
        $note = if ($evidenceGatedDimensions -contains $dim) { Get-EvidenceNote $dim $p } else { '' }
        $matrixRows += "<div><dt>$(Html-Attr $r[0])</dt><dd class=`"status-$($r[2])`">$(Html-Attr $r[1])</dd>$note</div>"
      }
      $matrix = "<dl class='receipt-fields verification-matrix'>" + ($matrixRows -join '') + "</dl>"
    }

    # evidence links from canonical evidence and legacy proofLinks
    $evidenceLinks = @()
    $seenEvidence = @{}
    if ($p.evidence) {
      foreach ($e in $p.evidence) {
        if ($e.url -and -not $seenEvidence.ContainsKey($e.url)) {
          $evidenceLinks += "<a href=`"$(Html-Attr $e.url)`" target=`"_blank`" rel=`"noopener`">$(Html-Attr $e.label)</a>"
          $seenEvidence[$e.url] = $true
        }
      }
    }
    if ($p.proofLinks -and $p.proofLinks.Count -gt 0) {
      foreach ($link in $p.proofLinks) {
        if ($link -and -not $seenEvidence.ContainsKey($link)) {
          $base = $link -split '/' | Select-Object -Last 1
          $evidenceLinks += "<a href=`"$(Html-Attr $link)`" target=`"_blank`" rel=`"noopener`">$(Html-Attr $base)</a>"
          $seenEvidence[$link] = $true
        }
      }
    }
    $evidenceHtml = if ($evidenceLinks.Count -gt 0) { "<dd>$($evidenceLinks -join ', ')</dd>" } else { '<dd style="color:var(--muted);">Not listed yet</dd>' }

    # typed verification timestamps
    $timestamps = @()
    $em = [char]0x2014
    if ($p.verification -and $p.verification.verifiedAt) {
      $timestamps += "$(Html-Attr (Get-VerificationStamp $p)) $em $(Html-Attr $p.verification.verifiedAt)"
    }
    if ($p.release -and $p.release.publishedAt) { $timestamps += "Published $em $(Html-Attr $p.release.publishedAt)" }
    if ($p.lastVerified -and (-not $p.verification -or -not $p.verification.verifiedAt)) { $timestamps += "$(Html-Attr (StateWord 'releaseReportDate')) $em $(Html-Attr $p.lastVerified)" }
    $timestampHtml = if ($timestamps.Count -gt 0) { "<dd>$($timestamps -join '<br>')</dd>" } else { '<dd style="color:var(--muted);">N/A</dd>' }

    # limits (custody text verbatim; A-13 website notes inside the item they qualify)
    $limitsHtml = ''
    if ($p.limits -and $p.limits.Count -gt 0) {
      $limitList = @($p.limits)
      $limItems = for ($limitIdx = 0; $limitIdx -lt $limitList.Count; $limitIdx++) { "<li>$(Html-Attr $limitList[$limitIdx])$(Get-LimitNoteHtml $p.id $limitIdx)</li>" }
      $limitsHtml = "<ul class='limits-list'>" + (@($limItems) -join '') + "</ul>"
    }

    # download action
    $dlUrl = if ($primaryArtifact -and $primaryArtifact.downloadUrl) { $primaryArtifact.downloadUrl } else { $p.downloadUrl }
    if ($p.presentation.downloadUnavailable -or [string]::IsNullOrWhiteSpace($dlUrl)) {
      $label = if ($p.presentation.downloadUnavailable) { 'Downloads currently unavailable' } elseif ($p.state -eq 'proof') { 'No public download yet' } else { 'Download coming soon' }
      $action = "<span class=`"button button-muted`" style=`"display:block; text-align:center;`" aria-disabled=`"true`">$(Html-Attr $label)</span>"
    } else {
      $ext = if (IsExternalUrl $dlUrl) { ' target="_blank" rel="noopener"' } else { '' }
      $dl = if (IsFileDownload $dlUrl) { ' download' } else { '' }
      $action = "<a class=`"button button-primary`" style=`"display:block; text-align:center;`" href=`"$(Html-Attr $dlUrl)`"$ext$dl>$(Html-Attr $t['downloadLabel'])</a>"
    }

    $build = if ($p.build) { Html-Attr $p.build } else { 'Release details coming soon.' }
    if ($p.presentation.downloadUnavailable) {
      $build = '<strong>' + (Html-Attr $p.presentation.downloadNotice) + '</strong> Historical release record: ' + $build
    }

    $cards += @"
        <article class="receipt-card" id="receipt-$(Html-Attr $p.id)" data-status="$(Html-Attr $p.productStatus)" data-platform="$(Html-Attr $t['platform'])">
          <div class="receipt-card-head">
            <div>
              <h3>$(Html-Attr $t['name'])</h3>
              <span class="platform-badge">$(Html-Attr $t['platform'])</span>
            </div>
            <span class="status-indicator $(Html-Attr $statusClass)">$(Html-Attr $ps)</span>
          </div>
          <p class="build-desc">$build</p>

          <div class="receipt-section receipt-release">
            <h4 class="receipt-section-title">Release</h4>
            <dl class="receipt-fields">
              <div><dt>Route</dt><dd>$routeLink</dd></div>
              <div><dt>Public version</dt>$verHtml</div>
              <div><dt>Release state</dt><dd>$(Html-Attr $t['releaseStatus'])</dd></div>
            </dl>
          </div>

          <div class="receipt-card-action">$action</div>
          <details class="receipt-details">
            <summary>Verification, artifact &amp; evidence <span aria-hidden="true">+</span></summary>
            <div class="receipt-details-grid">
              <div class="receipt-section">
                <h4 class="receipt-section-title">Verification</h4>
                $matrix
              </div>
              <div class="receipt-section">
                <h4 class="receipt-section-title">Artifact</h4>
                $shaBlock
              </div>
              <div class="receipt-section">
                <h4 class="receipt-section-title">Evidence</h4>
                <dl class="receipt-fields"><div><dt>Links</dt>$evidenceHtml</div><div><dt>Dates</dt>$timestampHtml</div></dl>
              </div>
            </div>
            $limitsHtml
          </details>
        </article>
"@
  }
  return ($cards -join "`n`n          ")
}

# ─────────────────────────────────────────────────────────────────────────────
# Prepare public/ output dir
# ─────────────────────────────────────────────────────────────────────────────
Write-Host "==> Rebuilding public/ from templates + partials + manifest"
if (Test-Path $publicDir) {
  try { Remove-Item $publicDir -Recurse -Force -ErrorAction Stop }
  catch {
    # Directory handle locked — clear contents and reuse
    Get-ChildItem $publicDir -Recurse -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
  }
}
if (-not (Test-Path $publicDir)) { New-Item -ItemType Directory $publicDir | Out-Null }

# ─────────────────────────────────────────────────────────────────────────────
# Process every template
# ─────────────────────────────────────────────────────────────────────────────
# H13-WEB — modular product registry + public-state adapter + generic renderer.
# Product enumeration comes from products/<id>/module.json (stable structural
# identity). Public product FACTS come through a ProductStateSource adapter —
# today backed by site-manifest.json; later swappable for a sanitized public
# API (ApiProductStateSource) without touching the renderer. Renderer, catalog,
# truth surface, and H12 discovery all enumerate the registry — never a
# hardcoded product-id list.

$KnownProductSections = @('hero','film','outcomes','how','story','get','onboard','faq','identity','evidence','privacy','related','final-cta','gallery','features','copy','guided-tour','devices','integrations','download','technical-record')
$KnownStructuredRenderers = @('outcomes','features','how','onboard','guided-tour','devices','integrations','faq','story','get','identity','evidence','privacy','related','final-cta','gallery','copy','download','technical-record')
$KnownHeroVariants = @('split','centered','cinematic','console','device','immersive')
$KnownLifecycles = @('draft','preview','public-eligible')
$KnownAtmospheres = @('archive','night','control-room','weather','carbon','memory','clean','foundry','none')
$ReservedRoutes = @('/','/software/','/truth/','/truth-files/','/proof/','/proof-standard/','/support/','/roadmap/','/api/','/assets/','/brand/','/reports/','/about/','/founders/','/pricing/','/terms/','/privacy/','/refund/','/404','/sitemap.xml','/robots.txt','/_redirects','/_headers','/.well-known/')

function Get-ProductRegistry {
  # Discovers products/*/module.json; returns ordered, validated module list.
  $modulesDir = $script:productsDir
  $modules = @()
  $regErrors = @()
  $moduleDirectoryNames = @{}
  if (Test-Path $modulesDir) {
    foreach ($dir in Get-ChildItem $modulesDir -Directory | Sort-Object Name) {
      $modPath = Join-Path $dir.FullName 'module.json'
      if (-not (Test-Path $modPath)) { $regErrors += "products/$($dir.Name)/: missing module.json"; continue }
      try { $m = Get-Content $modPath -Raw -Encoding UTF8 | ConvertFrom-Json }
      catch { $regErrors += "products/$($dir.Name)/module.json: invalid JSON — $($_.Exception.Message)"; continue }
      if ($m.id) { $moduleDirectoryNames[$m.id] = $dir.Name }
      $modules += $m
    }
  }
  $seenIds = @{}; $seenRoutes = @{}
  foreach ($m in $modules) {
    $tag = "module '$($m.id)'"
    if ([string]::IsNullOrWhiteSpace($m.id)) { $regErrors += "module missing id"; continue }
    if ($moduleDirectoryNames[$m.id] -ne $m.id) { $regErrors += "module directory must match module id '$($m.id)'" }
    if ($m.id -notmatch '^[a-z0-9]+(-[a-z0-9]+)*$') { $regErrors += "${tag}: unsafe slug '$($m.id)'" }
    if ($seenIds.ContainsKey($m.id)) { $regErrors += "${tag}: duplicate product id" }
    $seenIds[$m.id] = $true
    if ($m.route -ne "/$($m.id)/") { $regErrors += "${tag}: route '$($m.route)' must be /<id>/" }
    $routeKey = $m.route.ToLowerInvariant()
    if ($ReservedRoutes -contains $routeKey) { $regErrors += "${tag}: route collides with reserved route $($m.route)" }
    if ($seenRoutes.ContainsKey($routeKey)) { $regErrors += "${tag}: duplicate/case-colliding route $($m.route)" }
    $seenRoutes[$routeKey] = $true
    if ($m.visibility -notin @('visible','hidden')) { $regErrors += "${tag}: visibility must be visible|hidden (got '$($m.visibility)')" }
    if ($m.lifecycle -notin $KnownLifecycles) { $regErrors += "${tag}: lifecycle must be draft|preview|public-eligible" }
    if ($m.lifecycle -eq 'public-eligible' -and $m.visibility -ne 'visible') { $regErrors += "${tag}: public-eligible lifecycle requires visible presentation" }
    if ($m.lifecycle -in @('draft','preview') -and $m.visibility -ne 'hidden') { $regErrors += "${tag}: draft/preview lifecycle requires hidden visibility" }
    $commerceState = @($manifest.products | Where-Object { $_.id -eq $m.id } | Select-Object -First 1)[0]
    if (-not $m.commerce -or $m.commerce.status -notin @('FREE','PAID','COMING_SOON','UNAVAILABLE','WITHDRAWN') -or [string]::IsNullOrWhiteSpace([string]$m.commerce.label)) {
      $regErrors += "${tag}: commerce requires a supported status and visitor-facing label"
    } elseif ($commerceState) {
      $expectedCommerce = if ($commerceState.release.releaseStatus -eq 'WITHDRAWN') { 'WITHDRAWN' }
                          elseif ($commerceState.release.releaseStatus -eq 'PUBLIC_RELEASE' -and $commerceState.downloadUrl) { @('FREE','PAID') }
                          elseif ($commerceState.release.releaseStatus -in @('PUBLIC_RELEASE','RELEASE_CANDIDATE','ACTIVE_PROOF','HOLD')) { @('UNAVAILABLE','COMING_SOON') }
                          else { @('COMING_SOON','UNAVAILABLE') }
      if ($expectedCommerce -is [string]) { $expectedCommerce = @($expectedCommerce) }
      if ($m.commerce.status -notin $expectedCommerce) { $regErrors += "${tag}: commerce.status '$($m.commerce.status)' conflicts with canonical release/download state" }
      if ($m.commerce.status -eq 'FREE' -and $m.commerce.label -notmatch '(?i)^free download$') { $regErrors += "${tag}: FREE commerce must be labeled 'Free download'" }
      if ($m.commerce.status -eq 'WITHDRAWN' -and $m.commerce.label -notmatch '(?i)withdrawn.*no public download') { $regErrors += "${tag}: WITHDRAWN commerce must state withdrawal and no public download" }
      if ($m.commerce.status -eq 'PAID' -and [string]::IsNullOrWhiteSpace([string]$m.commerce.checkoutUrl)) { $regErrors += "${tag}: PAID commerce requires an explicit checkoutUrl; never infer one from a release URL" }
      if ($m.commerce.price -and $m.commerce.status -ne 'PAID') { $regErrors += "${tag}: price is only valid for PAID commerce" }
      if ($m.commerce.checkoutUrl) {
        if ([string]$m.commerce.checkoutUrl -notmatch '^https://') { $regErrors += "${tag}: commerce.checkoutUrl must use public HTTPS" }
        Test-PublicUrlSafe ([string]$m.commerce.checkoutUrl) "${tag} commerce checkoutUrl"
      }
    }
    if (-not ($m.order -is [int] -or $m.order -is [long] -or $m.order -is [double])) { $regErrors += "${tag}: numeric order required" }
    foreach ($s in @($m.sections)) {
      $type = if ($s -is [string]) { $s } else { [string]$s.type }
      if ($type -notin $KnownProductSections) { $regErrors += "${tag}: unknown section '$type'" }
      if ($s -isnot [string] -and $s -isnot [System.Management.Automation.PSCustomObject]) { $regErrors += "${tag}: section entries must be names or objects" }
      if ($s -is [System.Management.Automation.PSCustomObject] -and $type -notin $KnownStructuredRenderers) { $regErrors += "${tag}: no registered structured renderer for '$type'" }
    }
    if ($m.contentSource -and $m.contentSource -ne 'content.html') { $regErrors += "${tag}: contentSource must be content.html (no traversal/alt paths)" }
    if ($m.contentSource -and -not (Test-Path (Join-Path $modulesDir "$($m.id)\content.html"))) { $regErrors += "${tag}: missing content.html" }
    if (-not $m.contentSource -and @($m.sections).Count -eq 0) { $regErrors += "${tag}: structured modules require sections" }
    if ($m.schemaVersion -and $m.schemaVersion -ne 2) { $regErrors += "${tag}: schemaVersion must be 2 when specified" }
    if ($m.schemaVersion -eq 2) {
      if ($m.lifecycle -notin $KnownLifecycles) { $regErrors += "${tag}: schemaVersion 2 requires an explicit lifecycle" }
      if (-not $m.brand.name -or -not ($m.brand.mark -or $m.brand.logo)) { $regErrors += "${tag}: v2 brand.name and a product mark/logo are required" }
      if (-not $m.hero -or [string]::IsNullOrWhiteSpace($m.hero.headline) -or [string]::IsNullOrWhiteSpace($m.hero.kicker) -or [string]::IsNullOrWhiteSpace($m.hero.lede)) { $regErrors += "${tag}: v2 hero requires kicker, headline, and lede" }
      if ($m.hero -and $m.hero.variant -notin $KnownHeroVariants) { $regErrors += "${tag}: unsupported hero variant '$($m.hero.variant)'" }
      $knownSceneFamilies = @('archive-workbench','glass-ledger','immersive-staging','night-console','weather-instrument','capture-studio','release-control-plane')
      if ($m.hero.sceneFamily -and $m.hero.sceneFamily -notin $knownSceneFamilies) { $regErrors += "${tag}: hero.sceneFamily must identify a generic composition family" }
      foreach ($colorKey in @('accent','accentSecondary','background','surface','glow','text','muted')) {
        $value = [string]$m.theme.$colorKey
        if ($value -and $value -notmatch '^(#[0-9a-fA-F]{3}([0-9a-fA-F]{3})?|rgba?\(\s*(\d{1,3}\s*,\s*){2}\d{1,3}(\s*,\s*(0|1|0?\.\d+))?\s*\))$') { $regErrors += "${tag}: invalid theme.$colorKey; use hex or rgb(a)" }
      }
      if ($m.theme.atmosphere -and $m.theme.atmosphere -notin $KnownAtmospheres) { $regErrors += "${tag}: unsupported atmosphere '$($m.theme.atmosphere)'" }
      if ($m.lifecycle -eq 'public-eligible' -and -not $m.homepage) { $regErrors += "${tag}: public-eligible modules require homepage presentation metadata" }
      if ($m.homepage) {
        if ($m.homepage.role -ne 'studioPortfolio') { $regErrors += "${tag}: homepage.role must be studioPortfolio" }
        if ($m.homepage.tier -notin @('featured','major','secondary')) { $regErrors += "${tag}: homepage.tier must be featured|major|secondary" }
        if ($m.homepage.tier -eq 'major' -and $m.homepage.composition -notin @('media-left','media-right')) { $regErrors += "${tag}: major homepage tiers require composition media-left|media-right" }
        if ($null -ne $m.homepage.composition -and $m.homepage.composition -notin @('media-left','media-right')) { $regErrors += "${tag}: homepage.composition must be media-left|media-right when specified" }
        if ($m.homepage.presentation -notin @('feature','interface','editorial','standard','compact')) { $regErrors += "${tag}: homepage.presentation must be feature|interface|editorial|standard|compact" }
        if ($m.homepage.sceneFamily -and $m.homepage.sceneFamily -notin $knownSceneFamilies) { $regErrors += "${tag}: homepage.sceneFamily must identify a generic composition family" }
        if ($m.homepage.visibility -notin @('visible','hidden')) { $regErrors += "${tag}: homepage.visibility must be visible|hidden" }
        if (-not ($m.homepage.order -is [int] -or $m.homepage.order -is [long] -or $m.homepage.order -is [double])) { $regErrors += "${tag}: homepage.order must be numeric" }
        if ($null -ne $m.homepage.evidencePriority -and -not ($m.homepage.evidencePriority -is [int] -or $m.homepage.evidencePriority -is [long])) { $regErrors += "${tag}: homepage.evidencePriority must be a positive integer when specified" }
        if ($null -ne $m.homepage.evidencePriority -and [int]$m.homepage.evidencePriority -lt 1) { $regErrors += "${tag}: homepage.evidencePriority must be a positive integer when specified" }
        if ($m.homepage.slot -and $m.homepage.slot -ne 'shelf') { $regErrors += "${tag}: homepage.slot must be 'shelf' when declared (no other slot exists on the approved ledger page)" }
      }
      if ($m.placement -and $m.placement.PSObject.Properties['homepage']) { $regErrors += "${tag}: homepage placement is controlled by homepage presentation metadata; remove placement.homepage" }
      foreach ($asset in @($m.brand.mark, $m.brand.logo, $m.brand.monochrome, $m.hero.media.src, $m.hero.media.mobileSrc, $m.card.media)) {
        if (-not $asset) { continue }
        if ($asset -notmatch '^/assets/[a-zA-Z0-9._/-]+$' -or $asset.Contains('..')) { $regErrors += "${tag}: asset paths must be local /assets/... paths"; continue }
        $assetDiskPath = $null
        $moduleAssetPrefix = "/assets/products/$($m.id)/"
        $moduleDirectoryPath = Join-Path $modulesDir $m.id
        if ($asset.StartsWith($moduleAssetPrefix, [StringComparison]::Ordinal)) {
          $tail = $asset.Substring($moduleAssetPrefix.Length)
          if ($tail -eq 'brand/logo.svg') { $assetDiskPath = Join-Path $moduleDirectoryPath 'logo.svg' }
          elseif ($tail -eq 'brand/wordmark.svg') { $assetDiskPath = Join-Path $moduleDirectoryPath 'wordmark.svg' }
          elseif ($tail.StartsWith('media/')) { $assetDiskPath = Join-Path (Join-Path $moduleDirectoryPath 'media') ($tail.Substring(6).Replace('/','\')) }
        } else { $assetDiskPath = Join-Path $root ($asset.TrimStart('/').Replace('/','\')) }
        if ($assetDiskPath -and -not (Test-Path $assetDiskPath)) { $regErrors += "${tag}: referenced asset is missing ($asset)" }
      }
      foreach ($action in @($m.hero.primaryAction, $m.hero.secondaryAction)) {
        if ($action.href -and $action.href -notmatch '^(#[a-zA-Z0-9_-]+|/[a-zA-Z0-9._/-]+)$') { $regErrors += "${tag}: hero action href must be a local path or fragment" }
      }
      foreach ($section in @($m.sections | Where-Object { $_ -isnot [string] })) {
        if ($section.type -notin $KnownProductSections) { continue }
        if ($section.type -in @('outcomes','features') -and @($section.items).Count -gt 12) { $regErrors += "${tag}: section '$($section.type)' supports at most 12 items" }
        foreach ($item in @($section.items)) {
          if ($item.src -and ($item.src -notmatch '^/assets/[a-zA-Z0-9._/-]+$' -or $item.src.Contains('..'))) { $regErrors += "${tag}: section media paths must be local /assets/... paths" }
        }
      }
    }
    if (-not $m.meta -or [string]::IsNullOrWhiteSpace($m.meta.title) -or [string]::IsNullOrWhiteSpace($m.meta.description)) { $regErrors += "${tag}: meta.title + meta.description required" }
    $canonical = @($manifest.products | Where-Object { $_.id -eq $m.id }) | Select-Object -First 1
    if ($m.lifecycle -eq 'public-eligible') {
      if (-not $canonical) { $regErrors += "${tag}: publication gate denied; no canonical manifest product exists for '$($m.id)'" }
      elseif ($canonical.route -ne $m.route -or -not $canonical.visible -or $canonical.release.releaseStatus -notin @('PUBLIC_RELEASE','WITHDRAWN') -or $canonical.verification.status -ne 'VERIFIED' -or ($canonical.release.releaseStatus -eq 'PUBLIC_RELEASE' -and [string]::IsNullOrWhiteSpace([string]$canonical.release.publicVersion)) -or ($canonical.release.releaseStatus -eq 'WITHDRAWN' -and [string]::IsNullOrWhiteSpace([string]$canonical.release.withdrawnVersion))) {
        $regErrors += "${tag}: publication gate denied; route, visibility, verified provenance, and public or withdrawn release truth must agree with site-manifest.json"
      }
    }
  }
  foreach ($p in $manifest.products) {
    if ($p.visible -and -not $seenIds.ContainsKey($p.id)) { $regErrors += "manifest product '$($p.id)' has no module — registry is the enumeration source" }
  }
  if ($regErrors.Count) { throw "PRODUCT REGISTRY INVALID:`n" + ($regErrors | ForEach-Object { "  - $_" } | Out-String) }
  $script:allProductModules = @($modules | Sort-Object { [int]$_.order })
  $script:previewProductModules = @($script:allProductModules | Where-Object { $_.lifecycle -in @('draft','preview') })
  return @($script:allProductModules | Where-Object { $_.lifecycle -eq 'public-eligible' } | Sort-Object { [int]$_.order })
}

function New-ManifestProductStateSource($manifestData, $registry) {
  # The adapter boundary. Everything downstream consumes GetAll()/Get($id)
  # product-state objects — never $manifest.products directly. A future
  # ApiProductStateSource returns the same public-state contract over HTTP.
  $src = [PSCustomObject]@{ Kind = 'manifest'; Manifest = $manifestData; Registry = $registry }
  $src | Add-Member -MemberType ScriptMethod -Name GetAll -Value {
    # Every module-paired product — including hidden (hidden state may still be
    # referenced by name tokens on non-product pages).
    $byId = @{}; foreach ($p in $this.Manifest.products) { $byId[$p.id] = $p }
    return @($this.Registry | ForEach-Object { $byId[$_.id] } | Where-Object { $null -ne $_ })
  }
  $src | Add-Member -MemberType ScriptMethod -Name GetVisible -Value {
    # Visible modules only — the enumeration source for public surfaces.
    $byId = @{}; foreach ($p in $this.Manifest.products) { $byId[$p.id] = $p }
    return @($this.Registry | Where-Object { $_.lifecycle -eq 'public-eligible' -and $_.visibility -eq 'visible' } | ForEach-Object { $byId[$_.id] } | Where-Object { $null -ne $_ })
  }
  $src | Add-Member -MemberType ScriptMethod -Name Get -Value { param($id)
    return @($this.Manifest.products | Where-Object { $_.id -eq $id }) | Select-Object -First 1
  }
  return $src
}

# A state source whose data arrives from a foreign transport (JSON document
# shaped like the future public API response). Same GetAll/GetVisible/Get
# contract; the manifest is not consulted for product state on this path —
# it exists so the seam is exercised end-to-end, not merely asserted.
function New-FixtureApiProductStateSource($data, $registry) {
  $src = [PSCustomObject]@{ Kind = 'fixture-api'; Data = $data; Registry = $registry }
  $src | Add-Member -MemberType ScriptMethod -Name GetAll -Value {
    $byId = @{}; foreach ($p in $this.Data) { $byId[$p.id] = $p }
    return @($this.Registry | ForEach-Object { $byId[$_.id] } | Where-Object { $null -ne $_ })
  }
  $src | Add-Member -MemberType ScriptMethod -Name GetVisible -Value {
    $byId = @{}; foreach ($p in $this.Data) { $byId[$p.id] = $p }
    return @($this.Registry | Where-Object { $_.lifecycle -eq 'public-eligible' -and $_.visibility -eq 'visible' } | ForEach-Object { $byId[$_.id] } | Where-Object { $null -ne $_ })
  }
  $src | Add-Member -MemberType ScriptMethod -Name Get -Value { param($id)
    return @($this.Data | Where-Object { $_.id -eq $id }) | Select-Object -First 1
  }
  return $src
}

$productRegistry    = Get-ProductRegistry
$previewModule = $null
if ($PreviewProductId) {
  if ($PreviewProductId -notmatch '^[a-z0-9]+(-[a-z0-9]+)*$') { throw 'PreviewProductId must be a lowercase product slug.' }
  $previewModule = @($script:allProductModules | Where-Object { $_.id -eq $PreviewProductId }) | Select-Object -First 1
  if (-not $previewModule) { throw "Preview product '$PreviewProductId' has no validated module." }
}
if ($StateSourcePath) {
  # Fixture/alternate transport: a JSON document shaped like the public-state
  # response ({ products: [...] }) — the adapter seam, not the manifest.
  $stateDoc = Get-Content $StateSourcePath -Raw | ConvertFrom-Json
  $productStateSource = New-FixtureApiProductStateSource (@($stateDoc.products)) $script:allProductModules
} else {
  $productStateSource = New-ManifestProductStateSource $manifest $script:allProductModules
}
$allProductState    = @($productStateSource.GetVisible())
$allModuleState     = @($productStateSource.GetAll())
# The URL/contract policy runs on adapter output so every source — manifest or
# foreign — is held to the same public-state rules before emission.
Assert-PublicStateUrls $allModuleState

function Html-Text($value) { return [System.Net.WebUtility]::HtmlEncode([string]$value) }

function Render-StructuredSection($section) {
  $type = [string]$section.type
  $id = if ($section.id -match '^[a-zA-Z][a-zA-Z0-9_-]*$') { " id=`"$(Html-Attr $section.id)`"" } else { '' }
  $kicker = if ($section.kicker) { "<p class=`"kicker pp-kicker`">$(Html-Text $section.kicker)</p>" } else { '' }
  $title = if ($section.title) { "<h2>$(Html-Text $section.title)</h2>" } else { '' }
  $lede = if ($section.lede) { "<p>$(Html-Text $section.lede)</p>" } else { '' }
  switch ($type) {
    { $_ -in @('outcomes','features') } {
      $items = @($section.items | ForEach-Object {
        $note = if ($_.note) { "<p class=`"pp-scope-note`"><em>Note: $(Html-Text $_.note)</em></p>" } else { '' }
        "<article><h3>$(Html-Text $_.title)</h3><p>$(Html-Text $_.body)</p>$note</article>"
      }) -join "`n"
      return "<section class=`"pp-section pp-generated-section pp-generated-grid`"$id><div class=`"section-heading pp-section-head`">$kicker$title$lede</div><div class=`"pp-outcome-grid`">$items</div></section>"
    }
    'gallery' {
      $items = @($section.items | ForEach-Object {
        $src = [string]$_.src; $alt = Html-Attr $_.alt; $caption = Html-Text $_.caption
        "<figure class=`"app-shot`"><img src=`"$(Html-Attr $src)`" alt=`"$alt`" loading=`"lazy`" decoding=`"async`"/><figcaption>$caption</figcaption></figure>"
      }) -join "`n"
      return "<section class=`"pp-section pp-generated-section`"$id><div class=`"section-heading pp-section-head`">$kicker$title$lede</div><div class=`"pp-generated-gallery`">$items</div></section>"
    }
    'copy' {
      $body = @($section.paragraphs | ForEach-Object { "<p>$(Html-Text $_)</p>" }) -join "`n"
      return "<section class=`"pp-section pp-generated-section`"$id><div class=`"section-heading pp-section-head`">$kicker$title$lede</div><div class=`"pp-generated-copy`">$body</div></section>"
    }
    { $_ -in @('how','onboard','guided-tour','devices','integrations') } {
      $items = @($section.items | ForEach-Object { "<article><h3>$(Html-Text $_.title)</h3><p>$(Html-Text $_.body)</p></article>" }) -join "`n"
      return "<section class=`"pp-section pp-generated-section`"$id><div class=`"section-heading pp-section-head`">$kicker$title$lede</div><div class=`"pp-outcome-grid`">$items</div></section>"
    }
    'faq' {
      $items = @($section.items | ForEach-Object { "<div class=`"pp-faq-item`"><h3>$(Html-Text $_.title)</h3><p>$(Html-Text $_.body)</p></div>" }) -join "`n"
      $support = '<div class="pp-support pp-support-flush"><strong>Questions or a problem?</strong><span>The Support Hub covers checksums, downloads, and problem reports for every product.</span><a class="text-link" href="/support/">Visit the Support Hub ↗</a></div>'
      return "<section class=`"pp-faq pp-section pp-generated-section`"$id><div class=`"section-heading pp-section-head`">$kicker$title$lede</div>$items$support</section>"
    }
    { $_ -in @('story','get','identity','evidence','privacy','download','technical-record','final-cta','related') } {
      $body = @($section.paragraphs | ForEach-Object { "<p>$(Html-Text $_)</p>" }) -join "`n"
      return "<section class=`"pp-section pp-generated-section pp-generated-copy`"$id><div class=`"section-heading pp-section-head`">$kicker$title$lede</div>$body</section>"
    }
    default { return '' }
  }
}

function Render-ModuleHero($module, $product) {
  $hero = $module.hero
  $variant = if ($hero.variant) { [string]$hero.variant } else { 'split' }
  $mark = if ($module.brand.mark) { "<img class=`"product-module-mark`" src=`"$(Html-Attr $module.brand.mark)`" alt=`"`" width=`"30`" height=`"30`"/>" } else { '' }
  $brandName = if ($module.brand.name) { [string]$module.brand.name } else { [string]$product.name }
  $emphasis = if ($hero.emphasis) { "<em>$(Html-Text $hero.emphasis)</em>" } else { '' }
  $headline = Html-Text $hero.headline
  $media = ''
  if ($hero.media.src) {
    $dimensions = if ($hero.media.mobileSrc) { '' } else { Get-FoundryHeroDimensions $hero.media.src }
    $heroImage = "<img src=`"$(Html-Attr $hero.media.src)`" alt=`"$(Html-Attr $hero.media.alt)`"$dimensions loading=`"eager`" fetchpriority=`"high`" decoding=`"async`"/>"
    if (-not $hero.media.mobileSrc) {
      $responsiveHero = Get-FoundryHeroWebp $hero.media.src
      if ($responsiveHero) { $heroImage = '<picture>' + $responsiveHero + $heroImage + '</picture>' }
    }
    if ($hero.media.mobileSrc) {
      $heroImage = "<picture><source media=`"(max-width: 700px)`" srcset=`"$(Html-Attr $hero.media.mobileSrc)`"/>$heroImage</picture>"
    }
    $mediaAnchor = ''
    if ($hero.media.anchorId) {
      if ([string]$hero.media.anchorId -notmatch '^[a-z][a-z0-9-]*$') { throw "Invalid hero media anchorId: $($hero.media.anchorId)" }
      $mediaAnchor = ' id="' + (Html-Attr $hero.media.anchorId) + '"'
    }
    $captionHtml = Html-Text $hero.media.caption
    $media = '<figure class="app-shot hero-product-shot"' + $mediaAnchor + '>' + $heroImage + '<figcaption>' + $captionHtml + '</figcaption></figure>'
  }
  $primary = if ($hero.primaryAction.label -and $hero.primaryAction.href) { "<a class=`"button button-primary`" href=`"$(Html-Attr $hero.primaryAction.href)`">$(Html-Text $hero.primaryAction.label)</a>" } else { '' }
  $secondary = if ($hero.secondaryAction.label -and $hero.secondaryAction.href) { "<a class=`"text-link`" href=`"$(Html-Attr $hero.secondaryAction.href)`">$(Html-Text $hero.secondaryAction.label)</a>" } else { '' }
  $lede = Html-Text $hero.lede
  # A withdrawn release states its status in words directly under the headline.
  $statusLine = ''
  if ($product -and $product.release -and $product.release.releaseStatus -eq 'WITHDRAWN') {
    $dot = [char]0x00B7
    $statusParts = @()
    $heroPlatform = PlatformLabel $product
    if (-not [string]::IsNullOrWhiteSpace($heroPlatform)) { $statusParts += $heroPlatform }
    if (-not [string]::IsNullOrWhiteSpace([string]$product.release.withdrawnVersion)) { $statusParts += ('v' + [string]$product.release.withdrawnVersion) }
    $statusParts += 'no current download'
    $statusLine = '<p class="pp-hero-status" data-release-status="withdrawn"><strong>WITHDRAWN</strong> ' + (Html-Text ($dot + ' ' + ($statusParts -join (' ' + $dot + ' ')))) + '</p>'
  }
  $jointSvg = Get-FoundryJoint $module.id ('hero-' + $module.id)
  $joint = '<a class="hero-joint foundry-connection" href="/truth-files/' + $module.id + '/" data-world-link="' + $module.id + '"><span data-joint="' + $module.id + '">' + $jointSvg + '</span><span>Open Truth record ↗</span></a>'
  $layoutClass = if ($variant -eq 'centered') { 'pp-hero-layout pp-hero-centered' } else { "pp-hero-layout pp-hero-$variant" }
  return "<section class=`"product-hero pp-hero pp-module-hero`" id=`"overview`" data-hero-variant=`"$(Html-Attr $variant)`" data-scene-family=`"$(Html-Attr $hero.sceneFamily)`"><div class=`"product-identity`">$mark<span>$(Html-Text $brandName)</span><span class=`"identity-studio`">by The Proof Foundry</span></div><div class=`"$layoutClass`"><div class=`"product-copy`"><p class=`"kicker pp-kicker`">$(Html-Text $hero.kicker)</p><h1>$headline $emphasis</h1>$statusLine<p class=`"product-lede`">$lede</p><div class=`"studio-actions`">$primary$secondary</div></div><div class=`"hero-media`">$media$joint</div></div></section>"
}

function Render-ProductShell($module, [switch]$Template, [switch]$Preview) {
  # Generic product renderer: assembles the full page shell from module
  # metadata. Narrative markup lives in products/<id>/content.html (injected at
  # the content marker and still flows through the normal token pipeline).
  # Reusable shells (breadcrumb, related-products nav) are generated here —
  # never hand-maintained per product.
  $p = $productStateSource.Get($module.id)
  $name = Html-Attr $p.name
  $crumb = "<nav class=`"product-breadcrumb`" aria-label=`"Breadcrumb`"><a href=`"/software/`">All software</a><span aria-hidden=`"true`">/</span><span>$name</span></nav>"
  $related = "<nav class=`"studio-related`" aria-label=`"More software`"><span>More from the foundry</span>" +
    (($productRegistry | Where-Object { $_.visibility -eq 'visible' -and $_.id -ne $module.id } | ForEach-Object {
      $rp = $productStateSource.Get($_.id); "<a href=`"$($_.route)`">$(Html-Attr $rp.name)</a>" }) -join '') + "</nav>"
  if ($Preview) {
    $name = Html-Attr $module.brand.name
    $crumb = '<nav class="product-breadcrumb" aria-label="Breadcrumb"><a href="/__preview/software/">Preview catalog</a><span aria-hidden="true">/</span><span>' + $name + '</span></nav>'
    $related = '<nav class="studio-related" aria-label="Preview navigation"><a href="/__preview/software/">Back to preview catalog</a></nav>'
  }
  # Module JSON is authored data. Escape every string at its output boundary;
  # decode pre-existing HTML entities first because legacy meta uses &amp;.
  $metaTitle = Html-Attr ([System.Net.WebUtility]::HtmlDecode([string]$module.meta.title))
  $metaDesc  = Html-Attr ([System.Net.WebUtility]::HtmlDecode([string]$module.meta.description))
  $ogTitleRaw = if ($module.meta.ogTitle) { $module.meta.ogTitle } else { $module.meta.title }
  $ogTitle   = Html-Attr ([System.Net.WebUtility]::HtmlDecode([string]$ogTitleRaw))
  $viewport  = Html-Attr $(if ($module.meta.viewport) { $module.meta.viewport } else { 'width=device-width, initial-scale=1' })
  $robots    = Html-Attr $(if ($Preview) { 'noindex, nofollow' } elseif ($module.meta.robots) { $module.meta.robots } else { 'index, follow' })
  $themeTag  = if ($module.meta.themeColor) { "`n<meta content=`"$(Html-Attr $module.meta.themeColor)`" name=`"theme-color`"/>" } else { '' }
  $ogType    = Html-Attr $(if ($module.meta.ogType) { $module.meta.ogType } else { 'product' })
  $ogImage   = Html-Attr $(if ($module.meta.ogImage) { $module.meta.ogImage } else { 'https://theprooffoundry.com/brand/PF_SOCIAL_CARD.png' })
  $ogDescRaw = if ($module.meta.ogDescription) { $module.meta.ogDescription } else { $module.meta.description }
  $ogDesc    = Html-Attr ([System.Net.WebUtility]::HtmlDecode([string]$ogDescRaw))
  $twCard    = Html-Attr $(if ($module.meta.twitterCard) { $module.meta.twitterCard } else { 'summary_large_image' })
  $twImage   = Html-Attr $(if ($module.meta.twitterImage) { $module.meta.twitterImage } else { $ogImage })
  $twExtra   = ''
  if ($module.meta.twitterTitle) { $twExtra += "`n<meta content=`"$(Html-Attr ([System.Net.WebUtility]::HtmlDecode([string]$module.meta.twitterTitle)))`" name=`"twitter:title`"/>" }
  if ($module.meta.twitterDescription) { $twExtra += "`n<meta content=`"$(Html-Attr ([System.Net.WebUtility]::HtmlDecode([string]$module.meta.twitterDescription)))`" name=`"twitter:description`"/>" }
  $jsonLdTag = ''
  if ($module.jsonLd) {
    $jsonLd = ($module.jsonLd | ConvertTo-Json -Depth 20 -Compress).Replace('<','\u003c').Replace('>','\u003e').Replace('&','\u0026')
    $jsonLdTag = "`n<!-- Structured data carries identity only. No offers/availability claims. -->`n<script type=`"application/ld+json`">`n" + $jsonLd + "`n</script>"
  }
  $inlineCssTag = ''
  $themeAttrs = ''
  if ($module.schemaVersion -eq 2) {
    $themeMap = [ordered]@{ accent='--product-accent'; background='--product-bg'; accentSecondary='--product-accent-2'; surface='--product-surface'; glow='--product-glow'; text='--product-text'; muted='--product-muted' }
    $vars = @(); foreach ($key in $themeMap.Keys) { if ($module.theme.$key) { $vars += "$($themeMap[$key]):$($module.theme.$key)" } }
    $themeAttrs = if ($vars.Count) { " style=`"$(Html-Attr ($vars -join ';'))`"" } else { '' }
  } elseif ($module.inlineCss) { $inlineCssTag = "`n<style>" + $module.inlineCss + "</style>" }
  $pageMarker = if ($Preview) { '<!-- @page preview-' + $module.id + ' -->' } else { '<!-- @page ' + $module.id + ' -->' }
  $productMarker = if ($Preview) { '' } else { '<!-- @product ' + $module.id + ' -->' }
  $canonicalTag = if ($Preview) { '' } else { '<link href="https://theprooffoundry.com' + $module.route + '" rel="canonical"/>' }
  $bodyClass = if ($Preview) { 'studio product-page product-' + $module.id + ' pp-system product-preview' } else { 'studio product-page product-' + $module.id + ' pp-system' }
  $acquisitionAvailable = [bool]($p.release -and $p.release.releaseStatus -eq 'PUBLIC_RELEASE' -and -not [string]::IsNullOrWhiteSpace([string]$p.release.publicVersion) -and $p.verification.status -eq 'VERIFIED' -and -not $p.presentation.downloadUnavailable -and -not [string]::IsNullOrWhiteSpace([string]$p.downloadUrl))
  $acquisitionAttr = if ($acquisitionAvailable) { 'true' } else { 'false' }
  $shell = @"
<!doctype html>
$pageMarker
$productMarker
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta content="$viewport" name="viewport"/>
<title>$metaTitle</title>
<meta content="$metaDesc" name="description"/>
<meta content="$robots" name="robots"/>$themeTag
$canonicalTag
<meta content="$ogTitle" property="og:title"/>
<meta content="$ogDesc" property="og:description"/>
<meta content="$ogType" property="og:type"/>
<meta content="https://theprooffoundry.com$($module.route)" property="og:url"/>
<meta content="The Proof Foundry" property="og:site_name"/>
<meta content="$ogImage" property="og:image"/>
<meta content="$twCard" name="twitter:card"/>$twExtra
<meta content="$twImage" name="twitter:image"/>
<link href="/styles.css" rel="stylesheet"/>
<link rel="stylesheet" href="/studio.css">
<link rel="stylesheet" href="/experience.css">
<link rel="stylesheet" href="/product-page.css">
<link href="/brand/PF_HEADER_MARK.svg" rel="icon" type="image/svg+xml"/>$jsonLdTag$inlineCssTag
</head>
<body class="$bodyClass"$themeAttrs data-product-atmosphere="$(Html-Attr $module.theme.atmosphere)" data-acquisition-available="$acquisitionAttr">
<!-- @include header -->
<!-- @product-content -->
</body></html>
"@
  if ($Template) {
    # H14 shadow-asset mode: return the shell with @product-content and
    # {{product.*}} slots unresolved — the runtime renderer substitutes them
    # against live API state at request time.
    return $shell
  }
  # Inject the module's narrative content + generated shells at their markers.
  if ($module.contentSource) {
    $content = Read-File (Join-Path $script:productsDir "$($module.id)\content.html")
    $content = $content -replace '<!--\s*@product-breadcrumb\s*-->', $crumb
    $content = $content -replace '<!--\s*@product-related\s*-->',    $related
    if ($module.schemaVersion -eq 2 -and $module.hero) {
      $product = $productStateSource.Get($module.id)
      $genericHero = Render-ModuleHero $module $product
      $content = [regex]::Replace($content, '<!--\s*@product-hero\s*-->', [System.Text.RegularExpressions.MatchEvaluator]{ param($match) $genericHero })
      if ($content -match '<section class="product-hero\b') {
        $content = [regex]::Replace($content, '<section class="product-hero\b.*?</section>', [System.Text.RegularExpressions.MatchEvaluator]{ param($match) $genericHero }, [System.Text.RegularExpressions.RegexOptions]::Singleline, [TimeSpan]::FromSeconds(2))
      }
    }
    $structuredSections = @($module.sections | Where-Object { $_ -isnot [string] -and $_.type -ne 'faq' } | ForEach-Object { Render-StructuredSection $_ }) -join "`n"
    $content = [regex]::Replace($content, '<!--\s*@structured-sections\s*-->', [System.Text.RegularExpressions.MatchEvaluator]{ param($match) $structuredSections })
    $structuredFaqs = @($module.sections | Where-Object { $_ -isnot [string] -and $_.type -eq 'faq' } | ForEach-Object { Render-StructuredSection $_ }) -join "`n"
    $content = [regex]::Replace($content, '<!--\s*@structured-faq\s*-->', [System.Text.RegularExpressions.MatchEvaluator]{ param($match) $structuredFaqs })
  } else {
    $product = $productStateSource.Get($module.id)
    $generatedSections = @($module.sections | Where-Object { $_ -isnot [string] } | ForEach-Object { Render-StructuredSection $_ }) -join "`n"
    $content = "<main id=`"main-content`"><div class=`"product-shell`">$crumb" + (Render-ModuleHero $module $product) + $generatedSections + "</div></main>" + $related
  }
  # Ordinary links work without JavaScript. Only link to sections actually
  # present in the rendered narrative; availability remains a record, never
  # an implied installation permission.
  $wayfinding = @()
  $downloadLabel = if ($acquisitionAvailable) { 'Download' } else { 'Release status' }
  foreach ($section in @(@('overview','Overview'), @('try-it','Try it'), @('download',$downloadLabel), @('proof','Evidence'))) {
    if ($content -match ('\bid="' + [regex]::Escape($section[0]) + '"')) {
      $enhancement = if ($section[0] -eq 'try-it') { ' data-enhance hidden' } else { '' }
      $wayfinding += '<a href="#' + $section[0] + '" data-product-section="' + $section[0] + '"' + $enhancement + '>' + $section[1] + '</a>'
    }
  }
  if (-not $Preview) {
    $wayfinding += '<a href="/truth-files/' + (Html-Attr $module.id) + '/">Truth File</a>'
    $wayfinding += '<a href="/support/?product=' + (Html-Attr $module.id) + '#report">Help</a>'
  }
  $navigation = '<nav class="pf-product-navigation" aria-label="' + $name + ' page navigation"><span class="pf-product-navigation-name">' + $name + '</span><div>' + ($wayfinding -join '') + '</div></nav>'
  $content = $content.Replace($crumb, $crumb)
  $content = $content.Replace('<!-- @product-wayfinding -->', $navigation)
  $shell = $shell -replace '<!--\s*@product-content\s*-->', $content
  return $shell
}

# Map: source file  ->  output path under public/
# Product routes come from the registry; non-product routes stay literal.
$dirRoutes = @('founders','proof','roadmap','support','about','proof-standard','software','truth','truth-files','pricing','terms','privacy','refund')
$rootFiles = @('index.html','404.html')

# Pre-compute latest site verification so templates can inject it
$latestVerification = Build-LatestVerification

$headerPartial = Read-File (Join-Path $partialsDir 'header.html')
$footerPartial = Read-File (Join-Path $partialsDir 'footer.html')
$compactFooterPartial = Read-File (Join-Path $partialsDir 'footer-compact.html')

# Proof Ledger is presentation only. Selection contains IDs, never release facts.
# All consumers use the same registry and state-source adapter as product/truth pages.
function Get-LedgerEntries {
  $selection = Get-Content (Join-Path $root 'homepage-ledger.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  $featuredIds = @($selection.featured)
  if ($featuredIds.Count -ne 3 -or @($featuredIds | Select-Object -Unique).Count -ne 3) { throw 'Proof Ledger requires three unique presentation selections' }
  $entries = @()
  foreach ($module in $productRegistry) {
    if ($module.visibility -ne 'visible' -or $module.lifecycle -ne 'public-eligible') { continue }
    if ($module.placement -and $module.placement.catalog -eq $false) { continue }
    if ($module.homepage -and $module.homepage.visibility -eq 'hidden') { continue }
    $product = $productStateSource.Get($module.id)
    if (-not $product -or -not $product.visible) { continue }
    $rank = [array]::IndexOf($featuredIds, [string]$module.id)
    if ($rank -lt 0) { $rank = 100 + [int]$module.order }
    if ($product.release.releaseStatus -eq 'WITHDRAWN') { $rank += 10000 }
    $entries += [pscustomobject]@{ Module=$module; Product=$product; Rank=$rank }
  }
  return @($entries | Sort-Object Rank, { [int]$_.Module.order })
}

function LedgerArrowSvg {
  return '<svg class="ledger-arrow" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M4 12h15m-6-6 6 6-6 6"/></svg>'
}

function LedgerProductMark($module) {
  $src = if ($module.brand.mark) { [string]$module.brand.mark } else { [string]$module.brand.logo }
  if (-not $src) { return '' }
  return '<img class="ledger-product-mark" src="' + (Html-Attr $src) + '" alt="" width="49" height="49" loading="lazy"/>'
}

function LedgerPlatform($product) {
  $text = PlatformLabel $product
  if ($product.release.companionPublicVersion) {
    # Name the companion version as offered only when this site offers a companion file.
    $text += ' · companion v' + [string]$product.release.companionPublicVersion
    if (-not (Test-CompanionDownloadOffered $product)) { $text += ' not offered here' }
  }
  return $text
}

# Opens the homepage receipt inspector. The button carries only the product
# ID: pf-home.js reads the receipt from the generated /truth/ and
# /proof/index.json records when it is opened, so no release fact is copied
# into the page for it. Hidden until the script is running.
function LedgerReceiptButton($module) {
  return '<button type="button" class="ledger-receipt-button" data-receipt-open="' + (Html-Attr $module.id) + '" aria-haspopup="dialog" aria-controls="pf-receipt-dialog" hidden><svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="M6 3h12v18l-2-1.4-2 1.4-2-1.4-2 1.4-2-1.4L6 21z" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round"/><path d="M9 8h6M9 12h6" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/></svg>Inspect the receipt</button>'
}

function Build-LedgerFeatured {
  $selection = Get-Content (Join-Path $root 'homepage-ledger.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  $items = @()
  foreach ($entry in Get-LedgerEntries) {
    $m = $entry.Module; $p = $entry.Product
    if ($m.id -notin @($selection.featured) -or $p.release.releaseStatus -ne 'PUBLIC_RELEASE') { continue }
    if ($PortfolioReview -and $m.id -in @($script:portfolioReviewSlots.unfeaturedIds)) { continue }
    $name = if ($p.homeName) { [string]$p.homeName } else { [string]$p.name }
    $job = if ($m.card.tagline) { [string]$m.card.tagline } else { [string]$p.summary }
    $titleId = 'feature-' + $m.id + '-title'
    $version = VersionLabel $p
    $summary = if ($m.card.summary) { '<p class="ledger-summary">' + (Html-Text $m.card.summary) + '</p>' } else { '' }
    $caption = if ($m.homepage.mediaDisclosure) { '<figcaption>' + (Html-Text $m.homepage.mediaDisclosure) + '</figcaption>' } else { '' }
    $items += @"
<article class="ledger-instrument" data-ledger-feature="$(Html-Attr $m.id)" aria-labelledby="$(Html-Attr $titleId)"><div class="ledger-instrument-in">
  <figure class="ledger-feature-screen"><a class="ledger-feature-media" href="$(Html-Attr $m.route)"><span class="ledger-feature-glass"><picture class="pf-preview-picture">$(Build-PreviewWebpSource $m.card.media)<img src="$(Html-Attr $m.card.media)" alt="$(Html-Attr $m.card.mediaAlt)" width="640" height="366" loading="lazy" decoding="async"/></picture></span></a>$caption</figure>
  <div class="ledger-instrument-body"><div class="ledger-instrument-title">$(LedgerProductMark $m)<h3 id="$(Html-Attr $titleId)">$(Html-Text $name)</h3><span class="ledger-version"><span class="ledger-sr">Public version </span>$(Html-Text $version)</span></div><p class="ledger-job">$(Html-Text $job)</p>$summary<p class="ledger-platform">$(Html-Text (LedgerPlatform $p)) &#183; $(Html-Text ((VisitorAvailabilityLabel $p).Replace('_', ' ')))</p><div class="ledger-instrument-actions"><a class="ledger-button ledger-button-small" href="$(Html-Attr $m.route)">Explore $(Html-Text $name) $(LedgerArrowSvg)</a>$(LedgerReceiptButton $m)<a class="ledger-link" href="/truth-files/$(Html-Attr $m.id)/">Read the Truth File $(LedgerArrowSvg)</a></div></div>
</div></article>
"@
  }
  return ($items -join "`n")
}

function Build-LedgerIndex {
  $rows = @()
  foreach ($entry in Get-LedgerEntries) {
    $m = $entry.Module; $p = $entry.Product
    if ($PortfolioReview -and $m.id -in @($script:portfolioReviewSlots.unfeaturedIds)) { continue }
    $name = if ($p.homeName) { [string]$p.homeName } else { [string]$p.name }
    $withdrawn = $p.release.releaseStatus -eq 'WITHDRAWN'
    $version = if ($withdrawn) { '' } else { VersionLabel $p }
    $status = if ($withdrawn) { StateWord 'withdrawnHomeStatus' } else { (VisitorAvailabilityLabel $p).Replace('_', ' ') }
    $job = if ($withdrawn) { 'Full record available.' } elseif ($m.card.tagline) { [string]$m.card.tagline } else { [string]$p.summary }
    $rows += @"
<tr data-ledger-product="$(Html-Attr $m.id)" data-release-status="$(Html-Attr $p.release.releaseStatus)"><th scope="row"><span class="ledger-index-name">$(LedgerProductMark $m)<span>$(Html-Text $name)</span></span></th><td><span class="ledger-version">$(Html-Text $version)</span><span class="ledger-status">$(Html-Text $status)</span></td><td>$(Html-Text (LedgerPlatform $p))</td><td>$(Html-Text $job)</td><td><a class="ledger-link" href="$(Html-Attr $m.route)" aria-label="View $(Html-Attr $name) record">View $(LedgerArrowSvg)</a></td></tr>
"@
  }
  return ($rows -join "`n")
}

function Build-SupportProductOptions {
  return (@($productRegistry | Where-Object { $_.visibility -eq 'visible' -and $_.lifecycle -eq 'public-eligible' } | ForEach-Object {
    $p = $productStateSource.Get($_.id)
    '<option value="' + (Html-Attr $_.id) + '" data-record="/truth-files/' + (Html-Attr $_.id) + '/">' + (Html-Text $p.name) + '</option>'
  }) -join "`n")
}

function Build-LedgerSpecimen {
  $selection = Get-Content (Join-Path $root 'homepage-ledger.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  $specimenId = $selection.releaseSpecimen
  if ($PortfolioReview -and $specimenId -in @($script:portfolioReviewSlots.unfeaturedIds)) {
    $specimenId = @($selection.featured | Where-Object { $_ -notin @($script:portfolioReviewSlots.unfeaturedIds) }) | Select-Object -First 1
  }
  $entry = @(Get-LedgerEntries | Where-Object { $_.Module.id -eq $specimenId }) | Select-Object -First 1
  if (-not $entry -or $entry.Product.release.releaseStatus -ne 'PUBLIC_RELEASE') {
    return '<div class="ledger-record"><p>No current public release is selected. <a href="/proof/">Read the release records.</a></p></div>'
  }
  $p = $entry.Product; $m = $entry.Module
  $artifact = @($p.artifacts | Where-Object { $_.downloadUrl -eq $p.downloadUrl -and $_.sha256 -eq $p.sha256 }) | Select-Object -First 1
  if (-not $artifact -or [string]$artifact.sha256 -notmatch '^[a-f0-9]{64}$') { throw 'Proof Ledger specimen must bind an exact canonical artifact and digest' }
  $limits = @($p.limits)
  $limit = if ($limits.Count) { [string]$limits[0] } else { 'Read the public record for the scope and limitations of this release.' }
  $limitItems = (@($limits | ForEach-Object { '<li>' + (Html-Text ([string]$_)) + '</li>' }) -join '')
  $limitList = if ($limits.Count) { "<details><summary>All $($limits.Count) documented limitations</summary><ul>$limitItems</ul></details>" } else { '' }
  return @"
<article class="ledger-record" data-ledger-specimen="$(Html-Attr $m.id)" aria-label="$(Html-Attr $p.name) release record specimen"><dl>
  <dt>Product</dt><dd class="ledger-strong">$(Html-Text $p.name)</dd>
  <dt>Version</dt><dd class="ledger-current">$(Html-Text (VersionLabel $p))</dd>
  <dt>Platform</dt><dd>$(Html-Text $artifact.platform)</dd>
  <dt>Artifact</dt><dd>$(Html-Text $artifact.filename)</dd>
  <dt>SHA-256</dt><dd><code class="ledger-hash">$(Html-Text $artifact.sha256)</code></dd>
  <dt>Status</dt><dd class="ledger-current">$(Html-Text (VisitorAvailabilityLabel $p))</dd>
  <dt>Known limit</dt><dd class="ledger-prose">$(Html-Text $limit)</dd>
  </dl>$limitList<div class="ledger-actions">$(LedgerReceiptButton $m)<a class="ledger-link" href="/proof/#receipt-$(Html-Attr $m.id)">Full release record $(LedgerArrowSvg)</a><a class="ledger-link" href="/truth-files/$(Html-Attr $m.id)/">View Truth File $(LedgerArrowSvg)</a></div></article>
"@
}

function Process-Template($srcPath, $srcName, [string]$OverrideHtml) {
  # H13: when -OverrideHtml is supplied, render that generated markup instead of
  # reading $srcPath — lets Render-ProductShell feed module-built pages through
  # the identical pipeline (tokens, includes, asset versioning, H12 alternate
  # injection, icon, generated-file warning).
  $html = if ($PSBoundParameters.ContainsKey('OverrideHtml') -and $null -ne $OverrideHtml) { $OverrideHtml } else { Read-File $srcPath }

  if ($PortfolioReview) {
    # Review metadata is deliberately distinct; this is not a publication gate or an RG sandbox.
    $html = [regex]::Replace($html, '(?is)<meta\b(?=[^>]*\bname=["'']robots["''])[^>]*>', '')
    $html = $html.Replace('</head>', '<meta name="robots" content="noindex,nofollow"/>' + '</head>')
    $html = $html.Replace('<body', '<body data-portfolio-review="v1"')
    if ($srcName -in @('index.html', 'software.html')) {
      $reviewCssHash = (Get-FileHash (Join-Path $root 'portfolio-review.css') -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
      $html = $html.Replace('</head>', '<link rel="stylesheet" href="/portfolio-review.css?v=' + $reviewCssHash + '"/>' + '</head>')

    }
  }

  if ($srcName -eq 'software.html' -and $script:portfolioReviewSlots) {
    $directoryMarkup = [string]$script:portfolioReviewSlots.directory
    # Give directory art the same WebP treatment every other preview picture has:
    # wrap the <img> in a <picture> when a .webp sibling of the PNG exists.
    $directoryMarkup = [regex]::Replace($directoryMarkup, '(<figure class="directory-art">)<img\b([^>]*?)\bsrc="(/assets/[A-Za-z0-9_./-]+\.png)"([^>]*?)/?>(</figure>)', [System.Text.RegularExpressions.MatchEvaluator]{param($m)
      $webp = $m.Groups[3].Value -replace '\.png$', '.webp'
      if ([IO.File]::Exists((Join-Path $root $webp.TrimStart('/')))) {
        $m.Groups[1].Value + '<picture class="pf-preview-picture"><source type="image/webp" srcset="' + $webp + '"/><img' + $m.Groups[2].Value + 'src="' + $m.Groups[3].Value + '"' + $m.Groups[4].Value + '/></picture>' + $m.Groups[5].Value
      } else { $m.Value }
    })
    # Editorial inclusion cannot publish a registry-hidden module or a missing route.
    $visibleDirectoryModules = @($productRegistry | Where-Object { $_.visibility -eq 'visible' } | ForEach-Object { $_.id })
    foreach ($hiddenModule in @(Get-ChildItem -LiteralPath $script:productsDir -Directory | Where-Object { $_.Name -notin $visibleDirectoryModules })) {
      $hiddenEntry = '(?s)<article\b[^>]*data-directory-entry="' + [regex]::Escape($hiddenModule.Name) + '"[^>]*>.*?</article>'
      $directoryMarkup = [regex]::Replace($directoryMarkup, $hiddenEntry, '')
    }
    $html = $html.Replace('<!-- @directory-entries -->', $directoryMarkup)
    $html = $html.Replace('<!-- @directory-groups -->', [string]$script:portfolioReviewSlots.directoryGroups)
    $html = $html.Replace('<!-- @directory-systems -->', [string]$script:portfolioReviewSlots.directorySystems)
    $html = $html.Replace('<!-- @directory-records -->', [string]$script:portfolioReviewSlots.directoryRecords)
    if (-not $PortfolioReview) {
      $directoryCssHash = (Get-FileHash (Join-Path $root 'portfolio-review.css') -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
      $html = $html.Replace('</head>', '<link rel="stylesheet" href="/portfolio-review.css?v=' + $directoryCssHash + '"/></head>')
    }
  }

  # Give shared presentation assets content-derived URLs. A cached stylesheet
  # or script must not leave visitors on a previous design after publication.
  foreach ($assetName in @('styles.css', 'studio.css', 'experience.css', 'signature.css', 'product-page.css', 'truth-files.css', 'site.js', 'experience.js', 'h9-homepage.css', 'h9-software.css', 'h9-homepage.js', 'h9-software.js', 'pf-home.js')) {
    $assetPath = Join-Path $root $assetName
    $assetVersion = (Get-FileHash $assetPath -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
    $html = $html.Replace('"/' + $assetName + '"', '"/' + $assetName + '?v=' + $assetVersion + '"')
  }
  $worldCssPath = Join-Path $root 'foundry-world.css'
  if ($srcName -ne 'index.html' -and (Test-Path $worldCssPath)) {
    $worldVersion = (Get-FileHash $worldCssPath -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
    $worldLink = "<link href=`"/foundry-world.css?v=$worldVersion`" rel=`"stylesheet`"/>"
    $html = $html.Replace('</head>', "$worldLink`n</head>")
  }

  # Extract @page id
  $systemVersion = (Get-FileHash (Join-Path $root 'pf-foundry-system.css') -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
  $html = $html.Replace('</head>', "<link href=`"/pf-foundry-system.css?v=$systemVersion`" rel=`"stylesheet`"/>`n</head>")

  if ($srcName -eq 'index.html' -and $html.Contains('<!-- @ledger-specimen -->')) {
    $ledgerVersion = (Get-FileHash (Join-Path $root 'pf-home-ledger.css') -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
    $html = $html.Replace('"/pf-home-ledger.css"', '"/pf-home-ledger.css?v=' + $ledgerVersion + '"')
    $html = $html.Replace('<!-- @ledger-featured -->', (Build-LedgerFeatured))
    $html = $html.Replace('<!-- @ledger-index -->', (Build-LedgerIndex))
    $html = $html.Replace('<!-- @ledger-specimen -->', (Build-LedgerSpecimen))
  }
  if ($srcName -eq 'support.html') { $html = $html.Replace('<!-- @support-product-options -->', (Build-SupportProductOptions)) }
  $pageId = ''
  if ($html -match '<!--\s*@page\s+(\S+)\s*-->') { $pageId = $Matches[1] }
  $html = $html -replace '<!--\s*@page\s+\S+\s*-->\s*\r?\n?', ''

  # Extract @product slug (binds product tokens)
  $productSlug = ''
  if ($html -match '<!--\s*@product\s+(\S+)\s*-->') { $productSlug = $Matches[1] }
  $html = $html -replace '<!--\s*@product\s+\S+\s*-->\s*\r?\n?', ''

  # H12 reciprocal discovery: a page advertises rel="alternate" only when the
  # target is a true alternate representation of THIS document's meaning —
  # never as generic "related JSON". Binding keys on @page identity == manifest
  # route (never @product — that pragma is token-binding only; index.html binds
  # reality-gate for tokens but IS NOT its page). The only aggregate pair that
  # qualifies is /truth/ ↔ /truth/index.json (direct representation) and
  # /software/ ↔ /truth/index.json (same public catalog, reformulated).
  $truthAlternate = $null
  $pageModule = @($productRegistry | Where-Object { $_.visibility -eq 'visible' -and $_.route -eq "/$pageId/" }) | Select-Object -First 1
  if ($pageModule) {
    $truthAlternate = "/truth/products/$($pageModule.id).json"
  } elseif ($pageId -in @('truth', 'software') -and $html -match 'rel="canonical"') {
    # Canonical-gated: noindex pages (404 reuses @page home for nav state) never
    # advertise machine alternates.
    $truthAlternate = '/truth/index.json'
  }
  if ($truthAlternate) {
    $altTag = "  <link href=`"$truthAlternate`" rel=`"alternate`" title=`"Public Truth`" type=`"application/json`"/>"
    $html = $html -replace '</head>', "$altTag`n</head>"
  }

  # Resolve nav + cta
  $navLinks = Build-NavLinks $pageId
  $ctaCur = if ($pageId -eq 'support' -or $srcName -eq 'support.html') { ' aria-current="page"' } else { '' }
  $navCta = "<a class=`"button button-primary nav-cta`" href=`"$(Html-Attr $manifest.navCta.href)`"$ctaCur>$(Html-Attr $manifest.navCta.label)</a>"
  $header = $headerPartial
  $header = $header -replace [regex]::Escape('{{nav-links}}'), $navLinks
  $header = $header -replace [regex]::Escape('{{nav-cta}}'),   $navCta
  $footer = $footerPartial -replace [regex]::Escape('{{footer-products}}'), (Build-FooterProducts)
  $chrome = Get-FoundryChrome $header $footer
  $header = $chrome.Header
  $footer = $chrome.Footer

  # Inject partials
  $html = $html -replace '<!--\s*@include header\s*-->', $header
  # CP-0185 (owner directive, 2026-11-07): Unify welded navigation across all 6 pages.
  # The canonical welded six-key chain navigation (pf-route-chain) sits consistently
  # under the header on all six pages. No quicknav menu is injected.
  $html = $html.Replace('<!-- @route-chain -->', '')
  $html = $html -replace '<!--\s*@include footer\s*-->', $footer
  $html = $html -replace '<!--\s*@include compact-footer\s*-->', $footer

  # The H9 catalog moved to its own route; preserve frozen page source markup.
  $html = $html.Replace('href="/#products"', 'href="/software/"')

  # Inject product groups (homepage) — grouped sections, then any bare-marker grid
  $html = $html -replace '<!--\s*@product-groups\s*-->', (Build-ProductGroupSections)
  $html = $html -replace '<!--\s*@trust-strip\s*-->',    (Build-TrustStrip)
  $html = $html -replace [regex]::Escape('{{catalogSummary}}'), (Build-CatalogSummary)
  $publicCatalogCount = [string](Get-PublicCatalogCount)
  $html = $html.Replace('{{publicProductCount}}', $publicCatalogCount)
  $html = $html.Replace('<!-- @studio-evidence -->', (Build-StudioEvidence))
  $html = $html.Replace('<!-- @studio-portfolio -->', (Build-StudioPortfolio))
  $html = $html.Replace('<!-- @homepage-shelf -->', (Build-HomepageShelf))
  $html = $html.Replace('<!-- @studio-withdrawn -->', (Build-StudioWithdrawn))
  # The standalone catalog includes the featured product as a normal card.
  $catalogCards = (Build-ProductCards $null $true $true) -replace '<h4 class="card-name">', '<h3 class="card-name">' -replace '</h4>', '</h3>'
  $html = $html -replace '<!--\s*@all-products\s*-->', $catalogCards
  $html = $html -replace '<!--\s*@products\s*-->', (Build-ProductCards $null)

  # Inject receipt cards (receipts page)
  $script:ReceiptIndexRows = @()
  $html = $html -replace '<!--\s*@receipts\s*-->', (Build-ReceiptCards)
  if ($html.Contains('<!-- @receipt-index -->')) {
    $html = $html.Replace('<!-- @receipt-index -->', ('<p class="receipt-index-label" id="receipt-index-label">Jump to a receipt</p><ul class="receipt-index" aria-labelledby="receipt-index-label">' + ($script:ReceiptIndexRows -join '') + '</ul>'))
  }

  # Public truth index cards (/truth/ page) — same manifest model as the JSON
  $html = $html -replace '<!--\s*@truth-products\s*-->', (Build-TruthIndexCards)
  # A-07: the published canonical record. Only shared-truth builds write
  # /truth/v2/ and /truth/schema-v2.json, so only they may link them (fixture
  # builds would otherwise fail receipts T7 with dead links).
  if ($html.Contains('<!-- @truth-v2-record -->')) {
    $v2Record = ''
    if ($script:sharedReleaseTruth) {
      $v2Record = @"
        <article class="detail-card">
          <h3>Canonical record (v2)</h3>
          <p>The published canonical record is <a class="text-link" href="/truth/v2/index.json">/truth/v2/index.json</a>, with one record per product under <code class="inline">/truth/v2/products/</code>. Its schema is <a class="text-link" href="/truth/schema-v2.json">schema-v2.json</a>, and it carries a SHA-256 digest of the authored release model (<code class="inline">modelSha256</code>).</p>
          <p>That model is the build input <code class="inline">release-truth.json</code>, which is kept in source custody and is not published. <a class="text-link" href="/truth/index.json">/truth/index.json</a> (v1) and <a class="text-link" href="/site-manifest.json">/site-manifest.json</a> are derived compatibility views.</p>
        </article>
"@
    }
    $html = $html.Replace('<!-- @truth-v2-record -->', $v2Record)
  }

  # Truth Files index cards (/truth-files/ page)
  $html = $html -replace '<!--\s*@truth-files\s*-->', (Build-TruthFileCards)

  # Brand-level tokens
  $html = $html -replace [regex]::Escape('{{brand}}'),       (Html-Attr $manifest.brand)
  $html = $html -replace [regex]::Escape('{{tagline}}'),     (Html-Attr $manifest.tagline)
  $html = $html -replace [regex]::Escape('{{positioning}}'), (Html-Attr $manifest.positioning)

  # A-08: the resolver reports a product event from the release facts; it is not
  # a site verification. A-07: name only published records; fixture builds have
  # no /truth/v2/ output, so they carry no provenance sentence.
  $em = [char]0x2014
  $factsProvenance = if ($script:sharedReleaseTruth) { ' Release facts on this page are built from <code class="inline">release-truth.json</code>, an authored build input kept in source custody and not published; the published canonical record is <a class="text-link" href="/truth/v2/index.json">/truth/v2/index.json</a>.' } else { '' }
  if ($latestVerification.date) {
    $latestBlock = @"
<p>Most recent product release event: <strong>$(Html-Attr $latestVerification.product)</strong> $em $(Html-Attr $latestVerification.event) on <time datetime="$(Html-Attr $latestVerification.date)">$(Html-Attr $latestVerification.date)</time>.$factsProvenance</p>
"@
  } else {
    $latestBlock = @"
<p>No product release event is recorded.$factsProvenance</p>
"@
  }
  $html = $html.Replace('{{latestVerification.block}}', $latestBlock)

  # Site verification receipt link, from canonical data. Previously the date was a
  # literal in proof.html, so the receipt could silently disagree with the receipt
  # actually shipped (and did: the template said 2026-08-20 while nothing tied that
  # to any manifest value).
  if ($html.Contains('{{siteVerification.receiptLink}}') -and $manifest.siteVerification -and $manifest.siteVerification.receiptPath) {
    $rd = $manifest.siteVerification.receiptDate
    # Non-breaking hyphens (U+2011) keep the date atomic at 320-390px, where the
    # label wraps and a normal hyphen would split it ("2026-08-" / "20"). A nowrap
    # span cannot be used here: .button is a flex container, so the span would
    # become a separate flex item and reorder the label.
    $rdDisplay = $rd -replace '-', ([char]0x2011)
    # A-08: no published site receipt covers the current build, so the linked
    # receipt is labelled historical with what it actually covers. The label
    # belongs to one reviewed receipt; linking any other receipt fails the build
    # until its scope is reviewed and added here (B-07/K27 replaces this).
    $historicalReceiptScope = @{
      '/reports/deploy-receipts/2026-08-20-proof-foundry-site.md' = 'route checks and ForgeCast v0.3.3; its site commit is not part of the current site source history'
    }
    $receiptScope = $historicalReceiptScope[[string]$manifest.siteVerification.receiptPath]
    if (-not $receiptScope) { throw "No reviewed historical scope label for siteVerification receipt $($manifest.siteVerification.receiptPath) (A-08); describe what it covers before linking it." }
    $receiptLink = "<a class=`"button button-secondary`" href=`"$(Html-Attr $manifest.siteVerification.receiptPath)`" target=`"_blank`" rel=`"noopener`">Historical site receipt ($(Html-Attr $rdDisplay) $([char]0x00B7) $(Html-Attr $receiptScope))</a>"
  } else {
    $receiptLink = ''
  }
  $html = $html.Replace('{{siteVerification.receiptLink}}', $receiptLink)

  # Named product tokens for pages discussing several products.
  foreach ($namedProduct in $allModuleState) {
    $namedTokens = ProductTokens $namedProduct
    foreach ($key in $namedTokens.Keys) {
      $nv = [string]$namedTokens[$key]
      if ($script:MarkupProductTokens -notcontains $key) { $nv = Html-Attr $nv }
      $html = $html.Replace('{{products.' + $namedProduct.id + '.' + $key + '}}', $nv)
    }
  }
  if ($html -match '\{\{products\.[^}]+\}\}') { throw "Unresolved named product token in $srcName" }

  # Product tokens (if bound)
  if ($productSlug) {
    $bound = $null
    $bound = $productStateSource.Get($productSlug)
    if (-not $bound) { throw "Template $srcName binds @product $productSlug but no such product in manifest" }
    $tokens = ProductTokens $bound
    $html = Replace-ProductTokens $html $tokens -Strict
  } else {
    $html = Replace-ProductTokens $html @{}
  }

  # Avoid implicit /favicon.ico requests while preserving each page's explicit icon.
  $head = [regex]::Match($html, '(?is)<head\b[^>]*>.*?</head>')
  if (-not $head.Success) { throw "Missing HTML head in $srcName" }
  $iconLinks = @([regex]::Matches($head.Value, '(?is)<link\b[^>]*\brel\s*=\s*["'']([^"'']*)["'']') | Where-Object { ($_.Groups[1].Value -split '\s+') -contains 'icon' })
  if ($iconLinks.Count -eq 0) {
    $defaultIcon = '<link href="/brand/PF_HEADER_MARK.svg" rel="icon" type="image/svg+xml"/>' + "`n"
    $headWithIcon = [regex]::Replace($head.Value, '(?i)</head>', $defaultIcon + '</head>')
    $html = $html.Remove($head.Index, $head.Length).Insert($head.Index, $headWithIcon)
  }
  # The touch tile derives from the same micro mark, on an opaque steel ground.
  if ($html -notmatch '(?i)rel=["'']apple-touch-icon["'']') {
    $html = $html.Replace('</head>', "<link href=`"/brand/PF_HEADER_TOUCH.png`" rel=`"apple-touch-icon`"/>`n</head>")
  }

  # Generated-file warning (after doctype)
  # Preserve existing page bytes: site-manifest names the immediate derived
  # compatibility input. V2 provenance identifies the authored release model.
  $factSourceLabel = ''
  $warning = "<!-- GENERATED FILE - DO NOT EDIT. Source: $srcName + site-manifest.json$factSourceLabel. Run scripts/build-site.ps1 to rebuild. -->`r`n"
  $html = $html -replace '(<!doctype[^>]*>\s*\r?\n)', "`$1$warning"

  return (Complete-FoundryPresentation $html $srcName $pageId $productSlug)
}

# Root files
foreach ($f in $rootFiles) {
  $src = Join-Path $root $f
  if (-not (Test-Path $src)) { continue }
  $out = Process-Template $src $f
  $outPath = Join-Path $publicDir $f
  [System.IO.File]::WriteAllText($outPath, $out, [System.Text.Encoding]::UTF8)
}

# Directory-route files
foreach ($slug in $dirRoutes) {
  $src = Join-Path $root "$slug.html"
  if (-not (Test-Path $src)) { continue }
  $out = Process-Template $src "$slug.html"
  $dir = Join-Path $publicDir $slug
  New-Item -ItemType Directory $dir -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $dir 'index.html'), $out, [System.Text.Encoding]::UTF8)
}

# H13 product routes — generated by the generic renderer from module registry +
# state adapter. Route == module.route (legacy URLs preserved by construction).
foreach ($module in ($productRegistry | Where-Object { $_.visibility -eq 'visible' })) {
  $shell = Render-ProductShell $module
  $out = Process-Template $null "products/$($module.id)/module.json+content.html" -OverrideHtml $shell
  $dir = Join-Path $publicDir $module.id
  New-Item -ItemType Directory $dir -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $dir 'index.html'), $out, [System.Text.Encoding]::UTF8)
}

if ($previewModule) {
  $previewShell = Render-ProductShell $previewModule -Preview
  $previewHtml = Process-Template $null "preview/$($previewModule.id)" -OverrideHtml $previewShell
  $previewDir = Join-Path $publicDir "__preview\$($previewModule.id)"
  New-Item -ItemType Directory $previewDir -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $previewDir 'index.html'), $previewHtml, [System.Text.Encoding]::UTF8)
  $previewName = Html-Text $previewModule.brand.name
  $previewHeadline = if ($previewModule.card.tagline) { Html-Text $previewModule.card.tagline } else { Html-Text $previewModule.hero.headline }
  $previewRoute = "/__preview/$($previewModule.id)/"
  $previewCatalogShell = @"
<!doctype html>
<!-- @page preview-software -->
<html lang="en"><head><meta charset="utf-8"/><meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>Preview catalog · $(Html-Attr $previewName)</title><meta name="robots" content="noindex, nofollow"/>
<link rel="stylesheet" href="/styles.css"/><link rel="stylesheet" href="/studio.css"/><link rel="stylesheet" href="/product-page.css"/>
</head><body class="studio storefront product-preview">
<!-- @include header -->
<main id="main-content"><div class="product-shell"><p class="kicker">LOCAL PRESENTATION PREVIEW</p><h1>$(Html-Text $previewName)</h1><p>This draft is visible only in the local preview build. Canonical release truth has not been changed.</p>
<article class="product-card" data-product="$(Html-Attr $previewModule.id)"><img src="$(Html-Attr $previewModule.brand.mark)" alt="" width="72" height="72"/><h2>$(Html-Text $previewHeadline)</h2><p>$(Html-Text $previewModule.card.summary)</p><a class="button button-primary" href="$(Html-Attr $previewRoute)">Open product preview</a></article></div></main>
</body></html>
"@
  $previewCatalogHtml = Process-Template $null 'preview/software' -OverrideHtml $previewCatalogShell
  $previewCatalogDir = Join-Path $publicDir '__preview\software'
  New-Item -ItemType Directory $previewCatalogDir -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $previewCatalogDir 'index.html'), $previewCatalogHtml, [System.Text.Encoding]::UTF8)
  $previewRole = if ($previewModule.homepage -and $previewModule.homepage.role) { [string]$previewModule.homepage.role } else { 'excluded' }
  $previewPresentation = if ($previewModule.homepage.presentation) { [string]$previewModule.homepage.presentation } else { 'standard' }
  $previewMedia = if ($previewModule.card.media) { [string]$previewModule.card.media } else { [string]$previewModule.hero.media.src }
  $previewMediaAlt = if ($previewModule.card.mediaAlt) { [string]$previewModule.card.mediaAlt } else { [string]$previewModule.hero.media.alt }
  $previewHomeShell = @"
<!doctype html>
<!-- @page preview-home -->
<html lang="en"><head><meta charset="utf-8"/><meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>Local product showcase preview</title><meta name="robots" content="noindex, nofollow"/>
<link rel="stylesheet" href="/styles.css"/><link rel="stylesheet" href="/studio.css"/><link rel="stylesheet" href="/h9-homepage.css"/>
</head><body class="studio storefront h9-binding-home product-preview">
<!-- @include header -->
<main id="main-content"><p class="h9-kicker" style="padding:20px 4%">LOCAL-ONLY HOMEPAGE PRESENTATION · $(Html-Text $previewRole) / $(Html-Text $previewPresentation)</p>
<section class="studio-product-card" data-module="$(Html-Attr $previewModule.id)" data-presentation="$(Html-Attr $previewPresentation)" aria-labelledby="preview-home-title">
<a class="studio-product-media" href="$(Html-Attr $previewRoute)"><img src="$(Html-Attr $previewMedia)" alt="$(Html-Attr $previewMediaAlt)" loading="eager" decoding="async"/></a><div class="studio-product-copy"><p class="studio-kicker">$(Html-Text $previewName)</p><h1 id="preview-home-title">$(Html-Text $previewHeadline)</h1><p>$(Html-Text $previewModule.card.summary)</p><a class="studio-product-open" href="$(Html-Attr $previewRoute)">Open product preview →</a></div></section>
<p class="product-preview-notice"><a href="/__preview/software/">Preview catalog</a> · <a href="/__preview/$($previewModule.id)/">Product page</a></p></main>
</body></html>
"@
  $previewHomeHtml = Process-Template $null 'preview/home' -OverrideHtml $previewHomeShell
  $previewHomeDir = Join-Path $publicDir '__preview'
  New-Item -ItemType Directory $previewHomeDir -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $previewHomeDir 'index.html'), $previewHomeHtml, [System.Text.Encoding]::UTF8)
  Write-Host "==> Generated local-only preview: /__preview/$($previewModule.id)/ (noindex; excluded from public truth)" -ForegroundColor Cyan
}

# ─────────────────────────────────────────────────────────────────────────────
# ─────────────────────────────────────────────────────────────────────────────
# Generate machine-readable proof registry
# ─────────────────────────────────────────────────────────────────────────────
$proofDir = Join-Path $publicDir 'proof'
New-Item -ItemType Directory $proofDir -Force | Out-Null
$registry = Build-ProofRegistry
if ($script:sharedReleaseTruth) { $registry['releaseFactsSource'] = $script:sharedReleaseTruth.provenance }
$registryJson = $registry | ConvertTo-Json -Depth 10
$noBom = [System.Text.UTF8Encoding]::new($false)
[System.IO.File]::WriteAllText((Join-Path $proofDir 'index.json'), $registryJson, $noBom)
Write-Host "==> Generated proof registry: /proof/index.json" -ForegroundColor Green

# ─────────────────────────────────────────────────────────────────────────────
# Public truth surface (H11): deterministic, sanitized, versioned JSON contract.
# ─────────────────────────────────────────────────────────────────────────────
$truthSource = Get-SourceIdentity

$truth = Build-PublicTruth $truthSource
$truthDir = Join-Path $publicDir 'truth'
$truthProductsDir = Join-Path $truthDir 'products'
New-Item -ItemType Directory $truthProductsDir -Force | Out-Null

$truthIndexJson = $truth.index | ConvertTo-Json -Depth 12
Test-PublicTruthSafe $truthIndexJson 'truth/index.json'
[System.IO.File]::WriteAllText((Join-Path $truthDir 'index.json'), ($truthIndexJson + "`n"), $noBom)
foreach ($doc in $truth.products) {
  $docJson = $doc | ConvertTo-Json -Depth 12
  Test-PublicTruthSafe $docJson "truth/products/$($doc.id).json"
  [System.IO.File]::WriteAllText((Join-Path $truthProductsDir "$($doc.id).json"), ($docJson + "`n"), $noBom)
}
Copy-Item (Join-Path $root 'schemas\public-truth-v1.schema.json') (Join-Path $truthDir 'schema-v1.json') -Force
if ($script:sharedReleaseTruth) {
  Copy-Item (Join-Path $root 'schemas\public-truth-v2.schema.json') (Join-Path $truthDir 'schema-v2.json') -Force
}
if ($script:sharedReleaseTruth) {
  & node (Join-Path $root 'scripts/build-truth-v2.cjs') $publicDir
  if ($LASTEXITCODE -ne 0) { throw 'Rich public truth generation failed.' }
}
$truthSchemaLabel = 'schema-v1.json compatibility + schema-v2.json rich channels'
Write-Host "==> Generated public truth: /truth/index.json + $($truth.products.Count) product records + $truthSchemaLabel" -ForegroundColor Green

# PF-TF1: per-product Truth Files — human pages bound to the same truth source.
$truthFilesDir = Join-Path $publicDir 'truth-files'
foreach ($module in ($productRegistry | Where-Object { $_.visibility -eq 'visible' })) {
  $shell = Build-TruthFileShell $module $truthSource
  $out = Process-Template $null "truth-files/$($module.id)/shell" -OverrideHtml $shell
  $dir = Join-Path $truthFilesDir $module.id
  New-Item -ItemType Directory $dir -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $dir 'index.html'), $out, [System.Text.Encoding]::UTF8)
}
Write-Host "==> Generated Truth Files: /truth-files/ + $(($productRegistry | Where-Object {$_.visibility -eq 'visible'}).Count) product records" -ForegroundColor Green

# Copy authored V3 presentation assets
foreach ($v3Asset in @('foundry-connections.css','foundry-navigation.js','product-worlds.css','foundry-rooms.css')) {
  if (Test-Path (Join-Path $root $v3Asset)) { Copy-Item (Join-Path $root $v3Asset) $publicDir -Force }
}
# Copy static assets
# ─────────────────────────────────────────────────────────────────────────────
Copy-Item (Join-Path $root 'styles.css')     $publicDir -Force
Copy-Item (Join-Path $root 'pf-home-ledger.css') $publicDir -Force
Copy-Item (Join-Path $root 'pf-foundry-system.css') $publicDir -Force
Copy-Item (Join-Path $root 'studio.css')     $publicDir -Force
Copy-Item (Join-Path $root 'experience.css') $publicDir -Force
Copy-Item (Join-Path $root 'signature.css')  $publicDir -Force
Copy-Item (Join-Path $root 'product-page.css') $publicDir -Force
Copy-Item (Join-Path $root 'foundry-world.css') $publicDir -Force
Copy-Item (Join-Path $root 'experience.js') $publicDir -Force
# h9-homepage.css/.js and h9-software.js ship no referenced payload: no page or
# checker loads them. h9-software.css stays — the software directory links it.
if (Test-Path (Join-Path $root 'h9-software.css')) { Copy-Item (Join-Path $root 'h9-software.css') $publicDir -Force }
if (Test-Path (Join-Path $root 'truth-files.css')) { Copy-Item (Join-Path $root 'truth-files.css') $publicDir -Force }
if (Test-Path (Join-Path $root 'site.js'))   { Copy-Item (Join-Path $root 'site.js') $publicDir -Force }
# Homepage inspector. pf-truth-receipt.js holds no release values; it validates
# the published /truth/ records and reconciles them with /proof/index.json, in
# the browser and in check-home-receipt-truth.ps1.
Copy-Item (Join-Path $root 'pf-home.js') $publicDir -Force
if ($script:portfolioReviewSlots) { Copy-Item -LiteralPath (Join-Path $root 'portfolio-review.css') -Destination $publicDir }
Copy-Item (Join-Path $root 'pf-truth-receipt.js') $publicDir -Force
Copy-Item (Join-Path $root 'CNAME')          $publicDir -Force
Copy-Item (Join-Path $root 'robots.txt')     $publicDir -Force
Copy-Item (Join-Path $root 'sitemap.xml')    $publicDir -Force
if (Test-Path (Join-Path $root 'favicon.ico')) { Copy-Item (Join-Path $root 'favicon.ico') $publicDir -Force }
if (Test-Path (Join-Path $root '.well-known')) {
  $wellKnownOut = Join-Path $publicDir '.well-known'
  New-Item -ItemType Directory $wellKnownOut -Force | Out-Null
  Copy-Item (Join-Path $root '.well-known\*') $wellKnownOut -Recurse -Force
}
# This is a derived compatibility transport, never an upstream authored input.
# v1's immutable generatedFrom names this immediate materialized manifest.
$compatDocument = $manifest | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100
$compatDocument | Add-Member -NotePropertyName documentRole -NotePropertyValue 'DERIVED_V1_COMPATIBILITY'
$compatDocument | Add-Member -NotePropertyName generatedFrom -NotePropertyValue 'release-truth.json'
$compatManifest = $compatDocument | ConvertTo-Json -Depth 100
[IO.File]::WriteAllText((Join-Path $publicDir 'site-manifest.json'), ($compatManifest + "
"), $noBom)
if (Test-Path (Join-Path $publicDir 'brand')) { Remove-Item (Join-Path $publicDir 'brand') -Recurse -Force }
Copy-Item (Join-Path $root 'brand') $publicDir -Recurse -Force
if (Test-Path (Join-Path $publicDir 'assets')) { Remove-Item (Join-Path $publicDir 'assets') -Recurse -Force }
Copy-Item (Join-Path $root 'assets') $publicDir -Recurse -Force
# CP-0185 (owner directive 2026-11-07): Preview-only integration of repaired B+C on website hero
if ($PreviewHeroEmblem) {
  $previewHero460 = Join-Path $root 'review/main-finish/mark-g-candidates/refined_bc_hero_460.webp'
  $previewHero920 = Join-Path $root 'review/main-finish/mark-g-candidates/refined_bc_hero_920.webp'
  if (Test-Path $previewHero460) { Copy-Item $previewHero460 (Join-Path $publicDir 'brand/emblem/PF_MARK_G_TI_460.webp') -Force }
  if (Test-Path $previewHero920) { Copy-Item $previewHero920 (Join-Path $publicDir 'brand/emblem/PF_MARK_G_TI_920.webp') -Force }
}

# Module-local packaging: products/<id>/logo.svg + media/ are published under
# a deterministic, product-scoped asset path. SVG is accepted only as a passive
# image; active/external-reference SVG is rejected before it reaches public/.
$moduleAssetRegistry = @($productRegistry)
if ($previewModule) { $moduleAssetRegistry += $previewModule }
foreach ($module in $moduleAssetRegistry) {
  $moduleDir = Join-Path $script:productsDir $module.id
  $moduleAssetDir = Join-Path $publicDir "assets/products/$($module.id)"
  $logoPath = Join-Path $moduleDir 'logo.svg'
  if (Test-Path $logoPath) {
    $svg = Read-File $logoPath
    if ($svg -match '(?i)<\s*(script|foreignObject)\b|\son[a-z]+\s*=|(?:href|src)\s*=\s*[`"'']\s*(?:https?:|//|javascript:|data:)') { throw "products/$($module.id)/logo.svg is not a passive local image" }
    $brandOut = Join-Path $moduleAssetDir 'brand'; New-Item -ItemType Directory $brandOut -Force | Out-Null
    Copy-Item $logoPath (Join-Path $brandOut 'logo.svg') -Force
  }
  $wordmarkPath = Join-Path $moduleDir 'wordmark.svg'
  if (Test-Path $wordmarkPath) {
    $svg = Read-File $wordmarkPath
    if ($svg -match '(?i)<\s*(script|foreignObject|iframe|object|embed|animate|set|style)\b|\son[a-z]+\s*=|\sstyle\s*=|url\s*\(|(?:href|src)\s*=\s*["'']\s*(?:https?:|//|javascript:|data:)') { throw "products/$($module.id)/wordmark.svg is not a passive local image" }
    $brandOut = Join-Path $moduleAssetDir 'brand'; New-Item -ItemType Directory $brandOut -Force | Out-Null
    Copy-Item $wordmarkPath (Join-Path $brandOut 'wordmark.svg') -Force
  }
  $mediaPath = Join-Path $moduleDir 'media'
  if (Test-Path $mediaPath) {
    $mediaOut = Join-Path $moduleAssetDir 'media'; New-Item -ItemType Directory $mediaOut -Force | Out-Null
    foreach ($file in Get-ChildItem $mediaPath -File -Recurse) {
      if ($file.Extension -notin @('.png','.jpg','.jpeg','.webp','.avif','.mp4','.webm')) { throw "products/$($module.id)/media contains unsupported file type $($file.Extension)" }
      $relative = $file.FullName.Substring($mediaPath.Length).TrimStart('\','/')
      $destination = Join-Path $mediaOut $relative
      New-Item -ItemType Directory (Split-Path $destination) -Force | Out-Null
      Copy-Item $file.FullName $destination -Force
    }
  }
}

# ── H14 shadow runtime assets ─────────────────────────────────────────────────
# The /__h14/ namespace ships slot-templates the Pages Function resolves against
# live public-state API output at request time. These are the same module
# definitions and partials the static pipeline consumes — the runtime does not
# get a second product model. Everything under __h14 is generated; never edit.
$h14Dir = Join-Path $publicDir '__h14'
foreach ($sub in @('shells','content','modules','partials','pages','joints')) {
  New-Item -ItemType Directory (Join-Path $h14Dir $sub) -Force | Out-Null
}
foreach ($module in $productRegistry) {
  $mid = $module.id
  [System.IO.File]::WriteAllText((Join-Path $h14Dir "modules\$mid.json"), (Read-File (Join-Path $script:productsDir "$mid\module.json")), (New-Object System.Text.UTF8Encoding $false))
  if ($module.contentSource) { $runtimeContent = Read-File (Join-Path $script:productsDir "$mid\content.html") }
  else {
    $runtimeProduct = $productStateSource.Get($mid)
    $runtimeSections = @($module.sections | Where-Object { $_ -isnot [string] } | ForEach-Object { Render-StructuredSection $_ }) -join "`n"
    $runtimeContent = "<main id=`"main-content`"><div class=`"product-shell`">" + (Render-ModuleHero $module $runtimeProduct) + $runtimeSections + "</div></main>"
  }
  # Presentation is authored once; unresolved release tokens remain runtime-owned.
  if ($module.schemaVersion -eq 2 -and $module.hero) {
    $runtimeHero = Render-ModuleHero $module $null
    $runtimeHero = $runtimeHero.Replace('</h1>', '</h1><!-- @runtime-hero-status -->')
    $runtimeContent = [regex]::Replace($runtimeContent, '<!--\s*@product-hero\s*-->', [System.Text.RegularExpressions.MatchEvaluator]{param($match) $runtimeHero})
    $runtimeStructured = @($module.sections | Where-Object { $_ -isnot [string] -and $_.type -ne 'faq' } | ForEach-Object { Render-StructuredSection $_ }) -join "`n"
    $runtimeFaq = @($module.sections | Where-Object { $_ -isnot [string] -and $_.type -eq 'faq' } | ForEach-Object { Render-StructuredSection $_ }) -join "`n"
    $runtimeContent = $runtimeContent.Replace('<!-- @structured-sections -->', $runtimeStructured).Replace('<!-- @structured-faq -->', $runtimeFaq)
  }
  [System.IO.File]::WriteAllText((Join-Path $h14Dir "joints\$mid.html"), (Get-FoundryJoint $mid ('runtime-catalog-' + $mid)), (New-Object System.Text.UTF8Encoding $false))
  [System.IO.File]::WriteAllText((Join-Path $h14Dir "content\$mid.html"), $runtimeContent, (New-Object System.Text.UTF8Encoding $false))
  if ($module.visibility -eq 'visible') {
    # Shell with module meta resolved but runtime slots + product tokens intact:
    # the Function resolves {{product.*}} / {{products.*}} / @include /
    # @product-breadcrumb / @product-related against live API state.
    $shellTemplate = Render-ProductShell $module -Template
    # Bake asset-version URLs the same way Process-Template does.
    foreach ($assetName in @('styles.css','studio.css','experience.css','signature.css','product-page.css','site.js','experience.js','h9-homepage.css','h9-software.css','h9-homepage.js','h9-software.js')) {
      $assetPath = Join-Path $root $assetName
      if (Test-Path $assetPath) {
        $av = (Get-FileHash $assetPath -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
        $shellTemplate = $shellTemplate.Replace('"/' + $assetName + '"', '"/' + $assetName + '?v=' + $av + '"')
      }
    }
    $shellTemplate = Complete-FoundryPresentation $shellTemplate ('runtime/' + $mid) $mid $mid
    [System.IO.File]::WriteAllText((Join-Path $h14Dir "shells\$mid.html"), $shellTemplate, (New-Object System.Text.UTF8Encoding $false))
  }
}
$runtimeChrome = Get-FoundryChrome $headerPartial $footerPartial
foreach ($pn in @('header.html','footer.html','product-card.html')) {
  $partial = if ($pn -eq 'header.html') { $runtimeChrome.Header } elseif ($pn -eq 'footer.html') { $runtimeChrome.Footer } else { Read-File (Join-Path $partialsDir $pn) }
  # Main-site chain/footer links must keep catalog visits inside the shadow lane.
  $partial = $partial.Replace('href="/software/"', 'href="/__h14/software/"')
  [System.IO.File]::WriteAllText((Join-Path $h14Dir "partials\$pn"), $partial, (New-Object System.Text.UTF8Encoding $false))
}
# Page shells keep their @-markers; the runtime fills them.
foreach ($pg in @('software.html','truth.html')) {
  $pgHtml = Read-File (Join-Path $root $pg)
  if ($pg -eq 'software.html') {
    # The shadow runtime keeps its existing live-state card renderer. The public
    # editorial directory does not replace or freeze this independent API lane.
    $pgHtml = [regex]::Replace($pgHtml, '(?s)<form class="directory-finder".*?</form>', '')
    $pgHtml = $pgHtml.Replace('class="pf-directory-grid" id="directory-results"', 'class="products-grid" id="products-grid"')
    $pgHtml = $pgHtml.Replace('<!-- @directory-entries -->', '<!-- @all-products -->')
    # The runtime header keeps its key bank under the nameplate; the public page's bank marker has no role here.
    $pgHtml = $pgHtml.Replace("<!-- @route-chain -->`n", '').Replace('<!-- @route-chain -->', '')
    $pgHtml = [regex]::Replace($pgHtml, '(?s)<section class="directory-systems.*?</section>', '')
    $pgHtml = [regex]::Replace($pgHtml, '(?s)<p data-directory-empty.*?</p>', '')
    $pgHtml = $pgHtml.Replace('<!-- @directory-records -->', '').Replace("<script>document.documentElement.classList.add('h9-software-js')</script>", '')
    # A product link in the catalog shell stays in the shadow lane, as the runtime's own card and navigation links do
    # (Gate 1 on 4c4e6a4: the ProofShot history link sent shadow visitors to the public /proofshot/).
    foreach ($shadowModule in $productRegistry) { $pgHtml = $pgHtml.Replace('href="/' + $shadowModule.id + '/"', 'href="/__h14/' + $shadowModule.id + '/"') }
  }
  foreach ($assetName in @('styles.css','studio.css','experience.css','signature.css','product-page.css','site.js','experience.js','h9-homepage.css','h9-software.css','h9-homepage.js','h9-software.js')) {
    $assetPath = Join-Path $root $assetName
    if (Test-Path $assetPath) {
      $av = (Get-FileHash $assetPath -Algorithm SHA256).Hash.Substring(0,12).ToLowerInvariant()
      $pgHtml = $pgHtml.Replace('"/' + $assetName + '"', '"/' + $assetName + '?v=' + $av + '"')
    }
  }
  $pgId = [IO.Path]::GetFileNameWithoutExtension($pg)
  $pgHtml = Complete-FoundryPresentation $pgHtml $pg $pgId ''
  [System.IO.File]::WriteAllText((Join-Path $h14Dir "pages\$pg"), $pgHtml, (New-Object System.Text.UTF8Encoding $false))
}
# Sanitized site config the runtime needs to derive identical labels/taxonomy.
# Product state itself is NOT emitted here — that is the API's job.
$siteConfig = [ordered]@{
  brand               = $manifest.brand
  tagline             = $manifest.tagline
  positioning         = $manifest.positioning
  canonicalUrl        = $manifest.canonicalUrl
  statusTaxonomy      = $manifest.statusTaxonomy
  availabilityTaxonomy= $manifest.availabilityTaxonomy
  productGroups       = $manifest.productGroups
  proofRegistryPath   = $manifest.proofRegistryPath
  navLinks            = $manifest.nav
  navCta              = $manifest.navCta
  siteVerification    = $manifest.siteVerification
  labels              = $manifest.labels
}
[System.IO.File]::WriteAllText((Join-Path $h14Dir 'site-config.json'), ($siteConfig | ConvertTo-Json -Depth 20), (New-Object System.Text.UTF8Encoding $false))
$staticState = [ordered]@{ products = @($allProductState) }
[System.IO.File]::WriteAllText((Join-Path $h14Dir 'static-state.json'), ($staticState | ConvertTo-Json -Depth 30), (New-Object System.Text.UTF8Encoding $false))
# Registry index — the runtime's structural authority (visibility/order/route).
$registryIndex = @($productRegistry | ForEach-Object { [ordered]@{ id = $_.id; route = $_.route; order = $_.order; visibility = $_.visibility } })
[System.IO.File]::WriteAllText((Join-Path $h14Dir 'registry.json'), ($registryIndex | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding $false))
Write-Host "==> Emitted H14 shadow assets: /__h14/ ($(($productRegistry | Where-Object {$_.visibility -eq 'visible'}).Count) shells + modules + config)" -ForegroundColor Green

# assets/ ships published imagery only. Capture tooling has previously dropped
# diagnostic dumps here that carry local machine paths, so strip that class of
# file from the public output and say so out loud rather than shipping it.
$diagLeaks = @(Get-ChildItem (Join-Path $publicDir 'assets') -Recurse -File -Include '*-diag.json', '*.diag.json' -ErrorAction SilentlyContinue)
foreach ($leak in $diagLeaks) {
  Remove-Item $leak.FullName -Force
  Write-Host "    excluded diagnostic artifact from public output: $($leak.Name)" -ForegroundColor Yellow
}

# Expose deploy receipts publicly
if (Test-Path (Join-Path $root 'reports/deploy-receipts')) {
  $receiptsOut = Join-Path $publicDir 'reports/deploy-receipts'
  New-Item -ItemType Directory $receiptsOut -Force | Out-Null
  Copy-Item -Path (Join-Path $root 'reports/deploy-receipts\*') -Destination $receiptsOut -Recurse -Force
}

# ─────────────────────────────────────────────────────────────────────────────
# Generate _headers
#
# Cache-policy contract (2026-09-10): stable, human-readable filenames that are
# NOT content-fingerprinted must never carry `immutable` (the 2026-09-10
# stale-screenshot incident). Content-fingerprinted filenames (a `.<16-hex>.`
# segment produced by the responsive-image pipeline) are byte-stable by
# construction and DO get a long immutable rule, emitted per file below so the
# rule can never drift onto a mutable name.
# ─────────────────────────────────────────────────────────────────────────────
# Route rules derive from the registry + literal dir routes — no product list.
$headerRoutes = @(foreach ($r in ($dirRoutes + @($productRegistry | Where-Object { $_.visibility -eq 'visible' } | ForEach-Object { $_.id }))) { "/$r/`n  Cache-Control: no-cache, must-revalidate" })
$fingerprintedAssets = @(
  Get-ChildItem (Join-Path $publicDir 'assets'), (Join-Path $publicDir 'brand') -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '\.[0-9a-f]{16}\.' } |
    ForEach-Object { '/' + $_.FullName.Substring($publicDir.Length).TrimStart('\/') -replace '\\', '/' } |
    Sort-Object)
$immutableRules = @(foreach ($f in $fingerprintedAssets) { "$f`n  Cache-Control: public, max-age=31536000, immutable" })
$headersContent = @"
/*
  X-Content-Type-Options: nosniff
  Referrer-Policy: strict-origin-when-cross-origin
  Strict-Transport-Security: max-age=31536000; includeSubDomains
  X-Frame-Options: DENY
  Permissions-Policy: camera=(), microphone=(), geolocation=(), payment=(self "https://buy.paddle.com"), usb=(), interest-cohort=()
  Content-Security-Policy: default-src 'self'; script-src 'self' https://cdn.paddle.com https://static.cloudflareinsights.com; style-src 'self' 'unsafe-inline' https://cdn.paddle.com; img-src 'self' data: https://cdn.paddle.com; font-src 'self'; connect-src 'self'; frame-src https://buy.paddle.com; media-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'; upgrade-insecure-requests

/*.html
  Cache-Control: no-cache, must-revalidate

$($headerRoutes -join "`n")
/truth/*
  Cache-Control: no-cache, must-revalidate

/truth-files/*
  Cache-Control: no-cache, must-revalidate

/.well-known/security.txt
  Content-Type: text/plain; charset=utf-8
  Cache-Control: no-cache, must-revalidate

/__h14/*
  Cache-Control: no-cache, must-revalidate
  X-Robots-Tag: noindex, nofollow

/assets/*
  Cache-Control: public, max-age=0, must-revalidate

/brand/*
  Cache-Control: public, max-age=0, must-revalidate

$($immutableRules -join "`n")
"@
# utf8NoBOM explicitly: a BOM at the start of _headers would be read as part of the
# first rule and silently void it. PowerShell 7's -Encoding UTF8 is already BOM-less,
# but 5.1's is not, so state it rather than depend on the host version.

if ($PortfolioReview) {
  $headersContent += [Environment]::NewLine + '/*' + [Environment]::NewLine + '  X-Robots-Tag: noindex, nofollow' + [Environment]::NewLine
  $reviewMarker = '{"schema":"pf.local-review-artifact/v1","assignment":"CP-0175","releaseAuthority":"UNCHANGED","publicationAuthorized":false}'
  [IO.File]::WriteAllText((Join-Path $publicDir 'PORTFOLIO_REVIEW_ONLY.json'), $reviewMarker, [Text.UTF8Encoding]::new($false))
}
[System.IO.File]::WriteAllText((Join-Path $publicDir '_headers'), $headersContent, (New-Object System.Text.UTF8Encoding $false))

# Copy _redirects from root
Copy-Item (Join-Path $root '_redirects') $publicDir -Force

if ($script:portfolioReviewSlots) {
  & node (Join-Path $root 'scripts/portfolio-review.cjs') --verify-generated $publicDir
  if ($LASTEXITCODE -ne 0) { throw 'Generated editorial directory validation failed.' }
}

$productCount = $allProductState.Count
Write-Host "==> Build complete: public/ regenerated. $productCount visible products, $($dirRoutes.Count) directory routes." -ForegroundColor Green
exit 0
