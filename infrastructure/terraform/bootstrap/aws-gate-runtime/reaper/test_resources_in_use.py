import datetime as dt
import os
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import Mock

sys.path.insert(0, os.path.dirname(__file__))
import handler
from fake_account import LISTINGS, AwsError, FakeAccount

KEY_ID = '11111111-1111-1111-1111-111111111111'
KEY_ARN = f'arn:aws:kms:us-east-1:000000000002:key/{KEY_ID}'
OTHER_KEY_ARN = KEY_ARN.replace('1111-111111111111', '2222-222222222222')
ROLE = 'honua-gate-old-ConfigRecorderRole-AbCd'
ROLE_ARN = f'arn:aws:iam::000000000002:role/{ROLE}'
GONE = {'StackId': 'gone-id', 'StackName': 'honua-gate-old', 'StackStatus': 'DELETE_COMPLETE'}
LIVE = {'StackId': 'live-id', 'StackName': 'production', 'StackStatus': 'CREATE_COMPLETE'}


class ResourcesInUseTests(unittest.TestCase):
    """Role and key cleanup with the dry-run off: whatever is still in use stays."""

    def setUp(self):
        self.account = FakeAccount()
        self.cf, self.iam, self.kms = Mock(), Mock(), Mock()
        self.live_parameters, self.live_resources, self.aliases = [], [], []
        self.cf.get_paginator.side_effect = lambda operation: Mock(paginate=getattr(self, operation))
        self.cf.describe_stacks.side_effect = lambda StackName: {'Stacks': [
            LIVE | {'Parameters': self.live_parameters} if StackName == 'live-id' else GONE]}
        self.iam.get_paginator.side_effect = lambda operation: Mock(paginate=Mock(return_value=[
            {'Roles': [{'RoleName': ROLE}], 'PolicyNames': [], 'AttachedPolicies': []}]))
        self.kms.describe_key.return_value = {'KeyMetadata': {'KeyManager': 'CUSTOMER', 'KeyState': 'Enabled'}}
        self.kms.list_resource_tags.return_value = {'Tags': [{'TagKey': 'HonuaGate', 'TagValue': 'true'}]}
        self.kms.get_paginator.side_effect = lambda operation: Mock(paginate=getattr(self, operation))

    def list_stacks(self):
        return [{'StackSummaries': [GONE]}, {'StackSummaries': [LIVE]}]

    def list_stack_resources(self, StackName):
        key = {'ResourceType': 'AWS::KMS::Key', 'PhysicalResourceId': KEY_ID}
        return [{'StackResourceSummaries': self.live_resources if StackName == 'live-id' else [key]}]

    def list_aliases(self):
        return [{'Aliases': [{'AliasName': 'alias/aws/rds'}]}, {'Aliases': self.aliases}]

    def run_cleanup(self):
        return handler.reap_orphans(SimpleNamespace(
            cf=self.cf, iam=self.iam, kms=self.kms, client=self.account, dry_run=False))

    def assert_selected(self, roles, keys):
        self.assertEqual(self.run_cleanup(), {'roles': roles, 'keys': keys, 'dry_run': False})
        self.assertEqual(self.iam.delete_role.call_count, roles)
        self.assertEqual(self.kms.schedule_key_deletion.call_count, keys)

    def test_unused_role_and_key_are_still_selected(self):
        self.account.resources['DBSnapshots'] = [{'KmsKeyId': OTHER_KEY_ARN, 'SnapshotCreateTime': dt.datetime(2026, 1, 1)}]
        self.account.bucket_keys = {'plain': None, 'other': OTHER_KEY_ARN}
        self.live_parameters = [{'ParameterKey': 'CustomerKmsKeyArn', 'ParameterValue': OTHER_KEY_ARN}]
        self.assert_selected(roles=1, keys=1)

    def test_a_key_that_a_remaining_resource_uses_is_kept(self):
        for field, item in (
                ('DBSnapshots', {'SnapshotType': 'manual', 'KmsKeyId': KEY_ARN}),
                ('DBSnapshots', {'SnapshotType': 'awsbackup', 'KmsKeyId': KEY_ARN}),
                ('DBClusterSnapshots', {'KmsKeyId': KEY_ARN}),
                ('DBInstances', {'KmsKeyId': KEY_ARN}),
                ('DBInstances', {'PerformanceInsightsKMSKeyId': KEY_ARN}),
                ('DBInstances', {'MasterUserSecret': {'KmsKeyId': KEY_ARN}}),
                ('DBClusters', {'KmsKeyId': KEY_ARN}),
                ('DBInstanceAutomatedBackups', {'KmsKeyId': KEY_ARN}),
                ('DBClusterAutomatedBackups', {'KmsKeyId': KEY_ARN}),
                ('BackupVaultList', {'EncryptionKeyArn': KEY_ARN}),
                ('SecretList', {'KmsKeyId': KEY_ID}),
                ('SecretList', {'KmsKeyId': KEY_ARN, 'DeletedDate': dt.datetime(2026, 1, 1)}),
                ('logGroups', {'kmsKeyId': KEY_ARN}),
                ('trailList', {'KmsKeyId': KEY_ARN}),
                ('DeliveryChannels', {'s3KmsKeyArn': KEY_ARN})):
            with self.subTest(field=field, item=item):
                self.account.resources[field] = [item]
                self.assertEqual(self.run_cleanup()['keys'], 0)
                self.account.resources[field] = []
        self.kms.schedule_key_deletion.assert_not_called()

    def test_a_key_that_a_bucket_uses_is_kept(self):
        for reference in (KEY_ARN, KEY_ID):
            with self.subTest(reference=reference):
                self.account.bucket_keys = {'plain': None, 'encrypted': reference}
                self.assertEqual(self.run_cleanup()['keys'], 0)
        self.kms.schedule_key_deletion.assert_not_called()

    def test_a_key_used_through_its_alias_is_kept(self):
        self.aliases = [{'AliasName': 'alias/files', 'TargetKeyId': KEY_ID}]
        self.account.bucket_keys = {'encrypted': 'arn:aws:kms:us-east-1:000000000002:alias/files'}
        self.assertEqual(self.run_cleanup()['keys'], 0)
        self.kms.schedule_key_deletion.assert_not_called()

    def test_a_live_stack_with_another_name_keeps_what_it_borrows(self):
        self.live_parameters = [{'ParameterKey': 'WrappingKmsKeyArns', 'ParameterValue': f'{OTHER_KEY_ARN},{KEY_ARN}'},
                                {'ParameterKey': 'RoleArns', 'ParameterValue': f'first, {ROLE_ARN}'}]
        self.assert_selected(roles=0, keys=0)
        self.live_parameters = []
        self.live_resources = [{'PhysicalResourceId': KEY_ID}, {'PhysicalResourceId': ROLE}, {'ResourceStatus': 'CREATE_IN_PROGRESS'}]
        self.assert_selected(roles=0, keys=0)

    def test_the_role_of_the_config_recorder_is_kept(self):
        self.account.resources['ConfigurationRecorders'] = [{'name': 'default', 'roleARN': ROLE_ARN}]
        self.assert_selected(roles=0, keys=1)

    def test_a_refused_usage_read_keeps_every_role_and_key(self):
        self.account.bucket_keys = {'encrypted': OTHER_KEY_ARN}
        for refused in (*LISTINGS, ('s3', 'list_buckets'), ('s3', 'get_bucket_encryption')):
            with self.subTest(refused=refused):
                self.account.refused = {refused}
                with self.assertRaises(AwsError):
                    self.run_cleanup()
        self.iam.delete_role.assert_not_called()
        self.kms.schedule_key_deletion.assert_not_called()

    def test_a_refused_stack_or_alias_read_keeps_every_role_and_key(self):
        for client, operation in ((self.cf, 'describe_stacks'), (self.cf, 'get_paginator'), (self.kms, 'get_paginator')):
            with self.subTest(operation=operation):
                allowed = getattr(client, operation).side_effect
                getattr(client, operation).side_effect = AwsError('AccessDeniedException')
                with self.assertRaises(AwsError):
                    self.run_cleanup()
                getattr(client, operation).side_effect = allowed
        self.iam.delete_role.assert_not_called()
        self.kms.schedule_key_deletion.assert_not_called()


if __name__ == '__main__':
    unittest.main()
