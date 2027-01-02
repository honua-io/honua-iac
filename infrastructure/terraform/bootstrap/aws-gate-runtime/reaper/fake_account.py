"""An account whose listings hide what the real ones hide unless asked, for the usage reads of the reaper."""
from types import SimpleNamespace


class AwsError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.response = {'Error': {'Code': code, 'Message': code}}


class FakeAccount:
    def __init__(self):
        self.resources = {
            'DBSnapshots': [], 'DBClusterSnapshots': [], 'DBInstances': [], 'DBClusters': [],
            'DBInstanceAutomatedBackups': [], 'DBClusterAutomatedBackups': [], 'BackupVaultList': [],
            'SecretList': [], 'logGroups': [], 'trailList': [], 'ConfigurationRecorders': [], 'DeliveryChannels': []}
        self.bucket_keys = {}
        self.refused = set()

    def __call__(self, service):
        return FakeClient(self, service)

    def visible(self, field, request):
        if field == 'DBSnapshots':
            backup_managed = request.get('SnapshotType') == 'awsbackup'
            return [item for item in self.resources[field]
                    if (item.get('SnapshotType') == 'awsbackup') == backup_managed]
        if field == 'SecretList' and not request.get('IncludePlannedDeletion'):
            return [item for item in self.resources[field] if 'DeletedDate' not in item]
        return self.resources[field]


LISTINGS = {
    ('rds', 'describe_db_snapshots'): 'DBSnapshots',
    ('rds', 'describe_db_cluster_snapshots'): 'DBClusterSnapshots',
    ('rds', 'describe_db_instances'): 'DBInstances',
    ('rds', 'describe_db_clusters'): 'DBClusters',
    ('rds', 'describe_db_instance_automated_backups'): 'DBInstanceAutomatedBackups',
    ('rds', 'describe_db_cluster_automated_backups'): 'DBClusterAutomatedBackups',
    ('backup', 'list_backup_vaults'): 'BackupVaultList',
    ('secretsmanager', 'list_secrets'): 'SecretList',
    ('logs', 'describe_log_groups'): 'logGroups',
    ('cloudtrail', 'describe_trails'): 'trailList',
    ('config', 'describe_configuration_recorders'): 'ConfigurationRecorders',
    ('config', 'describe_delivery_channels'): 'DeliveryChannels',
}
UNPAGINATED_SERVICES = ('cloudtrail', 'config', 's3')


class FakeClient:
    def __init__(self, account, service):
        self.account, self.service = account, service

    def check_access(self, operation):
        if (self.service, operation) in self.account.refused:
            raise AwsError('AccessDeniedException')

    def get_paginator(self, operation):
        if self.service in UNPAGINATED_SERVICES:
            raise ValueError(f'{operation} has no paginator')
        return SimpleNamespace(paginate=lambda **request: self.pages(operation, request))

    def pages(self, operation, request):
        self.check_access(operation)
        field = LISTINGS[self.service, operation]
        yield {field: []}
        yield {field: self.account.visible(field, request)}

    def describe(self, operation):
        self.check_access(operation)
        field = LISTINGS[self.service, operation]
        return {field: self.account.resources[field]}

    def describe_trails(self, includeShadowTrails):
        return self.describe('describe_trails')

    def describe_configuration_recorders(self):
        return self.describe('describe_configuration_recorders')

    def describe_delivery_channels(self):
        return self.describe('describe_delivery_channels')

    def list_buckets(self):
        self.check_access('list_buckets')
        return {'Buckets': [{'Name': name} for name in self.account.bucket_keys]}

    def get_bucket_encryption(self, Bucket):
        self.check_access('get_bucket_encryption')
        key = self.account.bucket_keys[Bucket]
        if key is None:
            raise AwsError('ServerSideEncryptionConfigurationNotFoundError')
        return {'ServerSideEncryptionConfiguration': {'Rules': [
            {'ApplyServerSideEncryptionByDefault': {'SSEAlgorithm': 'aws:kms', 'KMSMasterKeyID': key}}]}}
