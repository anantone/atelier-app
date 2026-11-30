require "test_helper"

class JournauxTest < ActiveSupport::TestCase
  test "IP tronquée dans les journaux" do
    assert_equal "192.0.2.0/24", IpTronquee.de("192.0.2.77")
    assert_equal "2001:db8:85a3::/48", IpTronquee.de("2001:db8:85a3:8d3:1319:8a2e:370:7348")
    assert_equal "?", IpTronquee.de("n'importe quoi")
  end
end
