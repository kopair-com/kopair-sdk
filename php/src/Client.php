<?php
declare(strict_types=1);

namespace Kopair;

final class Client
{
    public function __construct(
        private string $key,
        private string $baseUrl = 'https://kopair.com/api/v1',
        private int $timeoutMs = 1500,
        private ?string $cacheDirectory = null,
        bool $autoRefresh = true,
        private int $refreshInterval = 60
    ) {
        if (!preg_match('/^kp_secret_(test_)?[a-f0-9]{64}$/D', $key)) {
            throw new \InvalidArgumentException('Invalid kopair server key');
        }
        if ($refreshInterval < 0 || $refreshInterval > 2147483 || $timeoutMs < 1 || !preg_match('~^(https://[A-Za-z0-9.-]+|http://127\.0\.0\.1)(:[0-9]+)?(/[A-Za-z0-9_./-]*)?$~D', $baseUrl)) {
            throw new \InvalidArgumentException('Invalid kopair configuration');
        }
        $this->cacheDirectory ??= sys_get_temp_dir() . '/kopair-' .
            substr(hash_hmac('sha256', $baseUrl, $key), 0, 24);
        if ($autoRefresh) $this->warm();
    }

    // PHP-FPM creates a client per request. Only one constructor per interval
    // fetches the rules, even with many concurrent requests or an outage.
    private function warm(): void
    {
        $dir = $this->cacheDirectory;
        if (!is_dir($dir) && !@mkdir($dir, 0700, true) && !is_dir($dir)) return;
        if (is_link($dir) || !is_writable($dir)) return;
        $file = $this->localPath($dir);
        $lock = @fopen($file . '.lock', 'c+');
        if (!$lock) return;
        try {
            if (!flock($lock, LOCK_EX | LOCK_NB)) return;
            $last = (int)stream_get_contents($lock);
            $age = time() - $last;
            if ($this->refreshInterval === 0 ? $this->ready() : ($age >= 0 && $age < $this->refreshInterval)) return;
            rewind($lock);
            ftruncate($lock, 0);
            fwrite($lock, (string)time());
            fflush($lock);
            $this->refreshLocal();
        } catch (\RuntimeException $error) {
            // Preserve a valid snapshot. A failed warm-up must not break the page.
        } finally {
            fclose($lock);
        }
    }

    public function ready(): bool
    {
        $file = $this->localPath($this->cacheDirectory);
        $data = json_decode((string)@file_get_contents($file), true);
        $age = time() - ($data['loaded'] ?? 0);
        return $age >= 0 && $age < 900;
    }

    // Use a private directory outside the document root, shared with the CLI worker.
    private function localPath(string $directory): string
    {
        return rtrim($directory, DIRECTORY_SEPARATOR) . DIRECTORY_SEPARATOR .
            'kopair-' . hash('sha256', $this->baseUrl . '|' . $this->key) . '.json';
    }

    public function refreshLocal(?string $directory = null): void
    {
        $file = $this->localPath($directory ?? $this->cacheDirectory);
        $loaded = time();
        try {
            $data = $this->post('config', []);
        } catch (\RuntimeException $error) {
            if (!in_array($error->getCode(), [401, 403, 404], true)) throw $error;
            $this->publish($file, []);
            throw $error;
        }
        $data['loaded'] = $loaded;
        $this->publish($file, $data);
    }

    private function publish(string $file, array $data): void
    {
        $temp = $file . '.' . bin2hex(random_bytes(12));
        $json = json_encode($data, JSON_THROW_ON_ERROR);
        try {
            if (file_put_contents($temp, $json) !== strlen($json) || !chmod($temp, 0600) ||
                !rename($temp, $file)) throw new \RuntimeException('Cannot publish kopair configuration');
        } finally {
            if (is_file($temp)) unlink($temp);
        }
    }

    /** Run once in a dedicated CLI process, never inside a web request. */
    public function runLocalWorker(?string $directory = null): never
    {
        $directory ??= $this->cacheDirectory;
        if ($this->refreshInterval === 0 || PHP_SAPI !== 'cli' || !is_dir($directory) || !is_writable($directory)) {
            throw new \InvalidArgumentException('Expected CLI, a positive refresh interval and a writable private directory');
        }
        while (true) {
            try {
                $this->refreshLocal($directory);
            } catch (\RuntimeException $e) {
                error_log('kopair configuration refresh failed (' . $e->getCode() . ')');
            }
            sleep($this->refreshInterval);
        }
    }

    private static function matches(array $rule, array $context): bool
    {
        if (!isset($rule['op'])) return in_array($context[$rule['field']] ?? null, $rule['values'], true);
        $all = $rule['op'] === 'all';
        foreach ($rule['conditions'] as $child) {
            if (self::matches($child, $context) !== $all) return !$all;
        }
        return $all;
    }

    private static function unit(string $client, string $visitor): string
    {
        if (preg_match('/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/iD', $visitor)) return strtolower($visitor);
        $hex = '';
        for ($i = 0; $i < 4; $i++) $hex .= hash('murmur3a', "kp:unit:$i|$client|visitor|$visitor");
        return vsprintf('%s%s-%s-%s-%s-%s%s%s', str_split($hex, 4));
    }

    public function getVariant(string $experiment, string $visitorId,
                                string $path = '/', ?string $variant = null, array $context = []): array
    {
        $empty = ['variant' => null, 'decision_id' => null];
        $file = $this->localPath($this->cacheDirectory);
        if (!is_file($file)) return $empty;
        $config = json_decode((string)file_get_contents($file), true);
        $x = $config['experiments'][$experiment] ?? null;
        $age = time() - ($config['loaded'] ?? 0);
        if (!$x || $age < 0 || $age >= min(900, $x['ttl'])) return $empty;
        if (!preg_match('/^[a-zA-Z0-9_.:-]{1,128}$/D', $visitorId) || strlen($path) > 500 ||
            preg_match('~^//|[\s\\\\*{}:?#%\x00-\x1f]~u', $path) || $x['external'] !== ($variant !== null)) {
            throw new \InvalidArgumentException('Invalid local decision input');
        }
        if (!array_filter($x['paths'], fn($prefix) => str_starts_with($path, $prefix))) return $empty;
        $fields = ['language','country','viewport','referrer','utm_source','utm_medium','utm_campaign'];
        $c = array_intersect_key($context, array_flip($fields));
        foreach ($x['rules'] as $rule) if (!self::matches($rule, $c)) return $empty;
        $uid = self::unit($config['client_id'], $visitorId);
        // Reduce each half separately to avoid overflow on 32-bit PHP (65536 % 10000 = 5536).
        $hash = hash('murmur3a', 'kp:v2|' . $uid . '|' . $x['salt']);
        $bucket = (hexdec(substr($hash, 0, 4)) * 5536 + hexdec(substr($hash, 4))) % 10000;
        foreach ($x['variants'] as $v) {
            if ($x['external'] ? $v['label'] !== $variant : $bucket >= $v['until']) continue;
            $display = ['e'=>$x['id'], 'u'=>$uid, 'v'=>$v['label'], 'p'=>$path,
                'n'=>vsprintf('%s%s-%s-%s-%s-%s%s%s', str_split(bin2hex(random_bytes(16)), 4)),
                'g'=>$x['grant'], 't'=>$config['issued_at'], 'age'=>$age, 'c'=>(object)$c];
            return ['variant'=>$v['label'], 'decision_id'=>'l1.' . json_encode($display,
                JSON_THROW_ON_ERROR | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES),
                'visual_changes'=>$v['visual']];
        }
        return $empty;
    }

    public function getVariantRemote(string $experiment, string $visitorId, string $path = '/',
                           ?string $variant = null, array $context = []): array
    {
        $body = ['experiment' => $experiment, 'visitor_id' => $visitorId, 'path' => $path];
        if ($variant !== null) $body['variant'] = $variant;
        if ($context) $body['context'] = $context;
        return $this->post('decide', $body);
    }

    public function exposure(string $decisionId): array
    {
        return $this->post('exposure', ['decision_id' => $decisionId]);
    }

    public function identify(string $visitorId, string $anonymousId): array
    {
        return $this->post('identify', ['visitor_id' => $visitorId, 'anonymous_id' => $anonymousId]);
    }

    public function track(string $visitorId, string $event, ?string $experiment = null,
        ?string $sessionId = null, ?string $eventId = null, ?string $anonymousId = null): array
    {
        $body = ['visitor_id' => $visitorId, 'event' => $event];
        if ($experiment !== null) $body['experiment'] = $experiment;
        if ($sessionId !== null) $body['session_id'] = $sessionId;
        if ($eventId !== null) $body['event_id'] = $eventId;
        if ($anonymousId !== null) $body['anonymous_id'] = $anonymousId;
        return $this->post('track', $body);
    }

    private function post(string $action, array $body): array
    {
        $curl = curl_init(rtrim($this->baseUrl, '/') . '/' . $action);
        curl_setopt_array($curl, [
            CURLOPT_POST => true,
            CURLOPT_POSTFIELDS => json_encode((object)$body, JSON_THROW_ON_ERROR),
            CURLOPT_HTTPHEADER => ['Authorization: Bearer ' . $this->key, 'Content-Type: application/json'],
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_TIMEOUT_MS => $this->timeoutMs
        ]);
        $raw = curl_exec($curl);
        $status = curl_getinfo($curl, CURLINFO_RESPONSE_CODE);
        if ($raw === false) throw new \RuntimeException('kopair unavailable');
        $data = json_decode($raw, true);
        if ($status < 200 || $status >= 300) {
            throw new \RuntimeException($data['error'] ?? 'kopair request failed', $status);
        }
        if ($action === 'config') {
            if (($data['version'] ?? null) !== 1 || empty($data['client_id']) || empty($data['issued_at']) ||
                !is_array($data['experiments'] ?? null)) throw new \RuntimeException('Invalid configuration');
            foreach ($data['experiments'] as $x) {
                if (empty($x['id']) || empty($x['salt']) || empty($x['grant']) || empty($x['paths']) ||
                    !is_array($x['rules'] ?? null) || empty($x['variants']) || empty($x['ttl'])) {
                    throw new \RuntimeException('Invalid experiment');
                }
            }
            return $data;
        }
        if (is_array($data)) {
            if ($action === 'decide' && array_key_exists('variant', $data) && array_key_exists('decision_id', $data)) {
                if ($data['variant'] === null && $data['decision_id'] === null) return $data;
                if (in_array($data['variant'], str_split('ABCDEFGH'), true) &&
                    is_string($data['decision_id']) && $data['decision_id'] !== '') return $data;
            }
            if ($action !== 'decide' && is_int($data['accepted'] ?? null) && ($data['rejected'] ?? null) === 0) {
                return $data;
            }
        }
        throw new \RuntimeException('Unexpected kopair response');
    }
}
